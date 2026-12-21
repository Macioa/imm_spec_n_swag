defmodule ImmSpecNSwag.ImmHeaders do
  @moduledoc """
  The headers an ImmutableStack endpoint sets and reads, for `ImmSpecNSwag.Headers`: its
  security headers plug, Plug's default cache-control, and the CORS origin.

  ## Examples

      config :imm_spec_n_swag,
        response_headers: ImmSpecNSwag.ImmHeaders.response(),
        request_headers: ImmSpecNSwag.ImmHeaders.request()
  """

  @string %{type: "string"}

  @doc "The headers on every ImmutableStack response."
  @spec response() :: [ImmSpecNSwag.Headers.header()]
  def response,
    do: [
      {"x-frame-options", header("Blocks framing.", "DENY")},
      {"x-content-type-options", header("Disables MIME sniffing.", "nosniff")},
      {"referrer-policy",
       header("Referrer sent cross-origin.", "strict-origin-when-cross-origin")},
      {"permissions-policy", header("Browser features the page may use.")},
      {"x-permitted-cross-domain-policies",
       header("Blocks Flash/PDF cross-domain policy files.", "none")},
      {"content-security-policy", header("Sources the page may load.")},
      {"cache-control",
       header(
         "Caching rule; Plug's default is private, no store.",
         "max-age=0, private, must-revalidate"
       )}
    ]

  @doc "The headers an ImmutableStack endpoint reads from requests."
  @spec request() :: [ImmSpecNSwag.Headers.header()]
  def request,
    do: [
      {"origin",
       %{
         schema: Map.put(@string, :format, "uri"),
         description: "Checked by CORS against the allowed origins."
       }}
    ]

  defp header(description), do: %{schema: @string, description: description}

  defp header(description, example),
    do: %{schema: Map.put(@string, :example, example), description: description}
end
