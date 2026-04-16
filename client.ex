defmodule HealthcareInterop.Client do
  @moduledoc """
  Shared HTTP client for all HealthcareInterop requests.

  Wraps Req (or falls back to :httpc) and handles:
  - Bearer token auth
  - Basic auth
  - OAuth2 client-credentials flow
  - Configurable timeouts and retries
  - Content-type negotiation (JSON, XML, FHIR+JSON, EDI)

  ## Usage

      client = HealthcareInterop.Client.new(
        base_url: "https://fhir.example.com",
        auth: {:bearer, "my_token"},
        timeout: 30_000
      )

      {:ok, response} = HealthcareInterop.Client.get(client, "/Patient/123",
        headers: [{"Accept", "application/fhir+json"}]
      )
  """

  @default_timeout 30_000
  @default_retries 2

  defstruct [
    :base_url,
    :auth,
    timeout: @default_timeout,
    retries: @default_retries,
    headers: []
  ]

  @type auth_opt ::
          {:bearer, String.t()}
          | {:basic, String.t(), String.t()}
          | {:oauth2, oauth2_opts()}
          | nil

  @type oauth2_opts :: %{
          token_url: String.t(),
          client_id: String.t(),
          client_secret: String.t(),
          scope: String.t() | nil
        }

  @type t :: %__MODULE__{
          base_url: String.t() | nil,
          auth: auth_opt(),
          timeout: non_neg_integer(),
          retries: non_neg_integer(),
          headers: [{String.t(), String.t()}]
        }

  @doc "Build a new client struct."
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    struct(__MODULE__, opts)
  end

  @doc "HTTP GET."
  @spec get(t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def get(%__MODULE__{} = client, path, opts \\ []) do
    request(client, :get, path, opts)
  end

  @doc "HTTP POST."
  @spec post(t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def post(%__MODULE__{} = client, path, opts \\ []) do
    request(client, :post, path, opts)
  end

  @doc "HTTP PUT."
  @spec put(t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def put(%__MODULE__{} = client, path, opts \\ []) do
    request(client, :put, path, opts)
  end

  @doc "HTTP DELETE."
  @spec delete(t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def delete(%__MODULE__{} = client, path, opts \\ []) do
    request(client, :delete, path, opts)
  end

  # ---------------------------------------------------------------------------
  # Internal
  # ---------------------------------------------------------------------------

  defp request(%__MODULE__{} = client, method, path, opts) do
    url = build_url(client.base_url, path)
    headers = build_headers(client, opts)
    body = Keyword.get(opts, :body, nil)
    query = Keyword.get(opts, :query, [])

    # Resolve auth (potentially async for OAuth2)
    with {:ok, auth_headers} <- resolve_auth(client.auth) do
      all_headers = headers ++ auth_headers
      do_request(method, url, all_headers, body, query, client.timeout, client.retries)
    end
  end

  defp do_request(method, url, headers, body, query, timeout, retries, attempt \\ 0) do
    full_url = append_query(url, query)

    result =
      if Code.ensure_loaded?(Req) do
        req_request(method, full_url, headers, body, timeout)
      else
        httpc_request(method, full_url, headers, body, timeout)
      end

    case result do
      {:error, reason} when attempt < retries ->
        :timer.sleep(trunc(:math.pow(2, attempt) * 500))
        do_request(method, url, headers, body, query, timeout, retries, attempt + 1)

      other ->
        other
    end
  end

  # Req-based implementation (preferred dep)
  defp req_request(method, url, headers, body, timeout) do
    req_opts =
      [
        method: method,
        url: url,
        headers: Map.new(headers),
        receive_timeout: timeout
      ]
      |> then(fn opts ->
        if body, do: Keyword.put(opts, :body, body), else: opts
      end)

    case apply(Req, :request, [req_opts]) do
      {:ok, %{status: status, body: resp_body, headers: resp_headers}} ->
        {:ok,
         %{
           status: status,
           body: resp_body,
           headers: resp_headers
         }}

      {:error, reason} ->
        {:error, {:http_error, reason}}
    end
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  # Fallback: erlang :httpc
  defp httpc_request(method, url, headers, body, timeout) do
    :inets.start()
    :ssl.start()

    httpc_headers = Enum.map(headers, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)
    url_cl = String.to_charlist(url)

    request =
      if body do
        content_type =
          Enum.find_value(headers, "application/json", fn
            {"Content-Type", ct} -> ct
            _ -> nil
          end)

        {url_cl, httpc_headers, String.to_charlist(content_type), body}
      else
        {url_cl, httpc_headers}
      end

    httpc_method = method |> Atom.to_string() |> String.upcase() |> String.to_atom()

    case :httpc.request(httpc_method, request, [{:timeout, timeout}], []) do
      {:ok, {{_, status, _}, resp_headers, resp_body}} ->
        {:ok,
         %{
           status: status,
           body: List.to_string(resp_body),
           headers: Enum.map(resp_headers, fn {k, v} -> {List.to_string(k), List.to_string(v)} end)
         }}

      {:error, reason} ->
        {:error, {:http_error, reason}}
    end
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  defp build_url(nil, path), do: path
  defp build_url(base, path) do
    base = String.trim_trailing(base, "/")
    path = if String.starts_with?(path, "/"), do: path, else: "/" <> path
    base <> path
  end

  defp append_query(url, []), do: url
  defp append_query(url, params) do
    query_string = URI.encode_query(params)
    if String.contains?(url, "?"), do: url <> "&" <> query_string, else: url <> "?" <> query_string
  end

  defp build_headers(%__MODULE__{headers: base_headers}, opts) do
    extra = Keyword.get(opts, :headers, [])
    base_headers ++ extra
  end

  defp resolve_auth(nil), do: {:ok, []}
  defp resolve_auth({:bearer, token}), do: {:ok, [{"Authorization", "Bearer #{token}"}]}

  defp resolve_auth({:basic, username, password}) do
    encoded = Base.encode64("#{username}:#{password}")
    {:ok, [{"Authorization", "Basic #{encoded}"}]}
  end

  defp resolve_auth({:oauth2, %{token_url: token_url, client_id: id, client_secret: secret} = opts}) do
    scope = Map.get(opts, :scope, "")

    body =
      URI.encode_query(%{
        "grant_type" => "client_credentials",
        "client_id" => id,
        "client_secret" => secret,
        "scope" => scope
      })

    headers = [{"Content-Type", "application/x-www-form-urlencoded"}]

    case do_request(:post, token_url, headers, body, [], @default_timeout, 1) do
      {:ok, %{status: 200, body: body}} ->
        token = parse_oauth2_token(body)
        {:ok, [{"Authorization", "Bearer #{token}"}]}

      {:ok, %{status: status}} ->
        {:error, {:oauth2_failed, status}}

      error ->
        error
    end
  end

  defp parse_oauth2_token(body) when is_map(body), do: Map.get(body, "access_token", "")

  defp parse_oauth2_token(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} -> Map.get(map, "access_token", "")
      _ -> ""
    end
  rescue
    _ -> ""
  end
end
