defmodule ImmSpecNSwag.Headers do
  @moduledoc """
  Documents the headers every response sends and every request may carry, which a router
  cannot show: those an endpoint's plugs set (security headers, cache-control) or read (origin).

  Each header is a name, or `{name, schema}` / `{name, %{schema: ..., description: ...}}`.

  ## Examples

      ImmSpecNSwag.Headers.apply(spec, response: ["cache-control"], request: [{"origin", %{type: "string", format: "uri"}}])
      # every response gets headers["cache-control"]; every operation gets an `origin` header parameter
  """

  @type header :: String.t() | {String.t(), map()}

  @doc "Adds the response and request headers to every operation of a spec."
  @spec apply(map(), keyword()) :: map()
  def apply(spec, opts) do
    response = opts |> Keyword.get(:response, []) |> Map.new(&response_header/1)
    request = opts |> Keyword.get(:request, []) |> Enum.map(&request_parameter/1)

    case {map_size(response), request} do
      {0, []} -> spec
      _ -> Map.update!(spec, :paths, &each_operation(&1, response, request))
    end
  end

  defp each_operation(paths, response, request),
    do:
      Map.new(paths, fn {path, ops} ->
        {path, Map.new(ops, fn {verb, op} -> {verb, operation(op, response, request)} end)}
      end)

  defp operation(op, response, request) do
    op
    |> Map.update(:responses, %{}, &with_response_headers(&1, response))
    |> with_request_headers(request)
  end

  defp with_response_headers(responses, headers),
    do:
      Map.new(responses, fn {status, response} ->
        {status, Map.update(response, :headers, headers, &Map.merge(headers, &1))}
      end)

  defp with_request_headers(op, []), do: op

  defp with_request_headers(op, params) do
    Map.update(op, :parameters, params, fn found ->
      named = for %{in: "header", name: name} <- found, do: String.downcase(name)
      found ++ Enum.reject(params, &(&1.name in named))
    end)
  end

  defp response_header({name, %{schema: _} = header}), do: {name, header}
  defp response_header({name, schema}), do: {name, %{schema: schema}}
  defp response_header(name), do: {name, %{schema: %{type: "string"}}}

  defp request_parameter(header) do
    {name, spec} = response_header(header)
    Map.merge(%{name: name, in: "header", required: false}, spec)
  end
end
