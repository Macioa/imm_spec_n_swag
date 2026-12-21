defmodule ImmSpecNSwag.Spec do
  @moduledoc """
  Serves an app's OpenAPI spec at /openapi.json: the routes its release wrote to priv, with the
  app's ApiSpec overrides merged over them on each request, so URLs that depend on where things
  run (the auth app's) come from the runtime config.

  ## Examples

      get("/openapi.json", ImmSpecNSwag.Spec, app: :my_app_web, spec: MyAppWeb.ApiSpec)
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: Map.new(opts)

  @impl true
  def call(conn, %{app: app} = opts) do
    case File.read(Application.app_dir(app, ImmSpecNSwag.spec_path(app))) do
      {:ok, json} ->
        conn |> put_resp_content_type("application/json") |> send_resp(200, merged(json, opts))

      {:error, _} ->
        conn |> send_resp(404, "No spec yet: run mix swagger.update") |> halt()
    end
  end

  defp merged(json, opts) do
    json
    |> Jason.decode!()
    |> deep_merge(stringify(overrides(opts[:spec])))
    |> Jason.encode_to_iodata!()
  end

  defp overrides(nil), do: %{}

  defp overrides(spec),
    do:
      if(Code.ensure_loaded?(spec) and function_exported?(spec, :overrides, 0),
        do: spec.overrides(),
        else: %{}
      )

  defp stringify(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)

  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(value), do: value

  defp deep_merge(left, right) when is_map(left) and is_map(right),
    do: Map.merge(left, right, fn _key, l, r -> deep_merge(l, r) end)

  defp deep_merge(_left, right), do: right
end
