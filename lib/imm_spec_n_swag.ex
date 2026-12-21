defmodule ImmSpecNSwag do
  @moduledoc """
  Typed OpenAPI specs for Phoenix apps. `mix swagger.update` writes each app's spec from its
  router to `priv/openapi.json`, and `ImmSpecNSwag.Spec` serves it at /openapi.json.

  Every setting sits under `config :imm_spec_n_swag`; an app's own
  `config :my_app, :imm_spec_n_swag` overrides them for that app.

  | Key | Default | What it does |
  | --- | --- | --- |
  | `:auto_swagger` | `true` | `mix swagger.update --auto` writes specs |
  | `:serve_swagger` | `true` | `ImmSpecNSwag.Spec` serves the spec |
  | `:spec_path` | `"priv/openapi.json"` | where an app keeps its spec |
  | `:error_schema` | `nil` | `{module, type}` documented as every 4xx/5xx body |
  | `:security_scheme` | `"auth"` | the securitySchemes name `@auth` points at |
  | `:scopes` | `ImmSpecNSwag.Auth` | module with `scopes/1`: a declaration's scopes |
  | `:pager` | `nil` | `{module, fun}` splitting paging params; module has `page_opts/0`, `page_params/0` |
  | `:schema_filter` | `nil` | `{module, fun}` filtering params by an Ecto schema's fields |
  | `:imm_auth_tags` | `false` | read controllers' `__auth_tags__/0` as scopes |
  | `:response_headers` | `[]` | `[{name, schema}]` or a preset module, documented on every response |
  | `:request_headers` | `[]` | `[{name, schema}]` or a preset module, documented on every operation |

  ## Examples

      iex> ImmSpecNSwag.enabled?(:serve_swagger)
      true
      iex> ImmSpecNSwag.get(:security_scheme)
      "auth"
  """

  @defaults [
    auto_swagger: true,
    serve_swagger: true,
    spec_path: "priv/openapi.json",
    error_schema: nil,
    security_scheme: "auth",
    scopes: ImmSpecNSwag.Auth,
    pager: nil,
    schema_filter: nil,
    imm_auth_tags: false,
    response_headers: [],
    request_headers: []
  ]

  @doc "A setting, from the app's own config, then the library's, then the default."
  @spec get(atom(), atom() | nil) :: term()
  def get(key, app \\ nil) do
    app_config = if app, do: Application.get_env(app, :imm_spec_n_swag, []), else: []

    Keyword.get_lazy(app_config, key, fn ->
      Application.get_env(:imm_spec_n_swag, key, Keyword.fetch!(@defaults, key))
    end)
  end

  @doc "Whether a flag (`:auto_swagger` or `:serve_swagger`) is on; both default to on."
  @spec enabled?(atom(), atom() | nil) :: boolean()
  def enabled?(flag, app \\ nil), do: get(flag, app) == true

  @doc "Where an app keeps its spec, under priv."
  @spec spec_path(atom() | nil) :: String.t()
  def spec_path(app \\ nil), do: get(:spec_path, app)
end
