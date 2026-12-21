# imm_spec_n_swag

Typed OpenAPI specs for Phoenix apps. You declare who may call each action with `@auth`, and `mix swagger.update` writes `priv/openapi.json`, which `ImmSpecNSwag.Spec` serves:

- **Responses** come from the `@spec` return types of the views and body helpers each action uses.
- **Requests** (query params, body fields and headers) come from what the action's source reads.
- **Security** comes from `@auth`.

It works in any Phoenix app, umbrella or not. The modules prefixed `Imm` hold ImmutableStack's own conventions and are optional.

## Install

```elixir
{:imm_spec_n_swag, github: "Macioa/imm_spec_n_swag", tag: "v0.1.0"}
```

## Use

```elixir
defmodule MyAppWeb.ItemController do
  use MyAppWeb, :controller
  use ImmSpecNSwag.DeclareAuth

  @auth scopes: ["items:read"]
  def show(conn, %{"id" => id}), do: render(conn, :show, item: Items.get!(id))
end
```

```elixir
# router.ex
get "/openapi.json", ImmSpecNSwag.Spec, app: :my_app, spec: MyAppWeb.ApiSpec
```

```sh
mix swagger.update          # the project's app, or every umbrella app with a router
mix swagger.update my_app   # only the named ones
```

## Config

Put settings under `config :imm_spec_n_swag`, or under `config :my_app, :imm_spec_n_swag` for one app. Every key is listed in `ImmSpecNSwag`'s docs.

| Key | Default | Use |
|---|---|---|
| `security_scheme` | `"auth"` | the securitySchemes name in your ApiSpec |
| `scopes` | `ImmSpecNSwag.Auth` | module with `scopes/1`, mapping an `@auth` declaration to scopes |
| `error_schema` | `nil` | `{module, type}` documented as every 4xx body |
| `pager` / `schema_filter` | `nil` | `{module, fun}` calls whose params are documented |
| `response_headers` / `request_headers` | `[]` | headers on every operation, or a preset module |
| `auto_swagger` / `serve_swagger` / `spec_path` | `true` / `true` / `"priv/openapi.json"` | |

## ImmutableStack pieces

| Module | What it is |
|---|---|
| `ImmSpecNSwag.ImmErrorBody` | ImmutableStack's error body types; compiled only when Ecto is present |
| `ImmSpecNSwag.ImmAccess` | `RequireAccess` options typed, with their scopes |
| `ImmSpecNSwag.ImmHeaders` | the security headers, cache-control and origin of an ImmutableStack endpoint |
| config `imm_auth_tags: true` | reads controllers' `__auth_tags__/0` |
