defmodule Mix.Tasks.Swagger.Update do
  @shortdoc "Writes the OpenAPI spec of each Phoenix app (or the named ones) for Swagger UI"
  @moduledoc """
  Infers an OpenAPI 3.1 spec of each app's /api routes from its router, JSON views and Ecto
  schemas (PhoenixSpec) and writes it to the app's `priv/openapi.json`, which
  `ImmSpecNSwag.Spec` serves at /openapi.json. A release runs it for the apps it holds (when
  `auto_swagger` is on); run it yourself to see route changes in development.

  ## Examples

      mix swagger.update                  # the project's app, or every umbrella app with a router
      mix swagger.update my_app_web       # only the named ones
      mix swagger.update --auto           # every app, when auto_swagger is on

  --auto runs only when auto_swagger is on, as a build that serves every app (the server image).

  Responses are typed from the code's typespecs (`ImmSpecNSwag.Typespec`): each action's
  answers are found in its controller (`ImmSpecNSwag.Responses`), the template it renders or
  the body function it sends, and the spec shows those functions' @spec return types; 4xx
  bodies are the config `:error_schema` type, when one is set. A controller that builds a body inline keeps PhoenixSpec's
  inferred shape, or its __openapi__/0 declaration:
  %{action => %{request: schema, parameters: [parameter], responses: %{status => schema}}},
  looked up by {OpenAPI path, verb}.

  Query parameters, request headers and body fields are what each action reads, found in its
  source (`ImmSpecNSwag.Requests`); a declared request or parameter wins over a found one.

  Each action's @auth (`__auth__/0`, see `ImmSpecNSwag.DeclareAuth`) sets its security, scopes
  and requirement text (`ImmSpecNSwag.Auth`); with config `:imm_auth_tags`, a controller with
  only ImmutableStack auth_tags exports __auth_tags__/0, whose names become its scopes. The
  config `:response_headers` and `:request_headers` go on every operation
  (`ImmSpecNSwag.Headers`). Action @docs and controller @moduledocs become
  the operations' and tags' descriptions.

  Swagger documents the JSON API, not the pages an app serves.

  Each app's router is its own module that uses Phoenix.Router. Outside an umbrella the
  project's own app is documented; from an umbrella root each app is a dependency, and while it
  compiles, it is the current project.
  """
  use Mix.Task

  alias ImmSpecNSwag.{Auth, Docs, Headers, Requests, Responses, Typespec}

  @impl Mix.Task
  def run(args) do
    {opts, names} = OptionParser.parse!(args, strict: [auto: :boolean])
    Mix.Task.run("compile")

    apps = if names == [], do: project_apps(), else: Enum.map(names, &String.to_atom/1)

    if opts[:auto] && !ImmSpecNSwag.enabled?(:auto_swagger, Mix.Project.config()[:app]),
      do: Mix.shell().info("Swagger: auto_swagger is off, no spec written"),
      else: Enum.each(apps, &report(&1, write(&1)))
  end

  @doc """
  Writes one app's spec, to its priv in the source and in the build (which a release has
  already copied, and which an app without a priv folder does not have yet). Apps without a
  router are skipped.
  """
  def write(app) do
    case router(app) do
      nil -> :skip
      router -> app |> outputs() |> write_all(spec(app, router))
    end
  end

  defp project_apps do
    case Mix.Project.apps_paths() do
      nil -> [Mix.Project.config()[:app]]
      paths -> Map.keys(paths)
    end
  end

  defp report(app, {:ok, paths}), do: Mix.shell().info("Swagger: #{app} (#{paths} paths)")
  defp report(_app, :skip), do: :ok

  defp spec(app, router) do
    spec =
      [router: router, title: title(app), version: "1.0.0"]
      |> PhoenixSpec.OpenAPI.generate()
      |> Map.put_new(:components, %{schemas: %{}})

    {error, schemas} = error_schema(ImmSpecNSwag.get(:error_schema, app), spec.components.schemas)
    scheme = ImmSpecNSwag.get(:security_scheme, app)
    tags? = ImmSpecNSwag.get(:imm_auth_tags, app)

    %{spec | components: Map.put(spec.components, :schemas, schemas)}
    |> Map.update!(:paths, &api_paths/1)
    |> Map.update!(:paths, &with_auth_tags(&1, router, tags?, scheme))
    |> infer_requests(router)
    |> declare_types(router, error)
    |> typed(router, scheme: scheme, scopes: ImmSpecNSwag.get(:scopes, app), error: error)
    |> Headers.apply(
      response: ImmSpecNSwag.get(:response_headers, app),
      request: ImmSpecNSwag.get(:request_headers, app)
    )
  end

  defp error_schema(nil, schemas), do: {nil, schemas}
  defp error_schema({module, type}, schemas), do: Typespec.type_ref(module, type, schemas)

  defp typed(spec, router, auth_opts) do
    routes = routes(router)
    auth = Auth.declarations(router)
    components = spec.components.schemas

    {paths, components} =
      Enum.map_reduce(spec.paths, components, fn {path, ops}, acc ->
        {ops, acc} =
          Enum.map_reduce(ops, acc, fn {verb, op}, acc ->
            route = routes |> Map.get({to_string(path), to_string(verb)}, []) |> List.first()
            {op, acc} = typed_operation(op, route, {auth, auth_opts}, acc)
            {{verb, op}, acc}
          end)

        {{path, Map.new(ops)}, acc}
      end)

    used =
      for {_path, ops} <- paths,
          {_verb, op} <- ops,
          tag <- Map.get(op, :tags, []),
          into: MapSet.new(),
          do: tag

    tags = router |> controller_tags() |> Enum.filter(&MapSet.member?(used, &1.name))

    %{spec | paths: Map.new(paths), components: %{spec.components | schemas: components}}
    |> Map.update(:tags, tags, &(&1 ++ tags))
    |> without_unused_schemas()
  end

  defp without_unused_schemas(spec) do
    used = spec |> Map.delete(:components) |> referenced(spec.components.schemas, MapSet.new())

    update_in(
      spec.components.schemas,
      &Map.filter(&1, fn {name, _} -> MapSet.member?(used, name) end)
    )
  end

  defp referenced(value, schemas, seen) do
    value
    |> refs()
    |> Enum.reject(&MapSet.member?(seen, &1))
    |> Enum.reduce(seen, fn name, acc ->
      referenced(schemas[name], schemas, MapSet.put(acc, name))
    end)
  end

  defp refs(value),
    do:
      Regex.scan(~r{#/components/schemas/([^"]+)}, Jason.encode!(value), capture: :all_but_first)
      |> List.flatten()
      |> Enum.uniq()

  defp typed_operation(op, nil, _auth, acc), do: {op, acc}

  defp typed_operation(op, %{plug: controller, plug_opts: action}, {auth, auth_opts}, acc) do
    {responses, acc} = typed_responses(op.responses, Responses.of(controller, action), acc)

    op =
      %{op | responses: Map.new(responses)}
      |> Map.put(:tags, [tag(controller)])
      |> documented(controller, action)
      |> authorized(auth[{controller, action}], auth_opts)

    {op, acc}
  end

  defp typed_responses(responses, answers, acc) do
    {typed, acc} =
      answers
      |> Enum.group_by(& &1.status)
      |> Enum.map_reduce(acc, fn {status, group}, acc ->
        {schemas, acc} = Enum.map_reduce(group, acc, &answer_schema/2)
        {{to_string(status), group, Enum.reject(schemas, &is_nil/1)}, acc}
      end)

    typed = Enum.reject(typed, fn {_status, _group, schemas} -> schemas == [] end)
    {Enum.reduce(typed, without_typed_success(responses, typed), &put_typed/2), acc}
  end

  defp answer_schema(%{body: {:render, view, template}}, acc),
    do: Typespec.return_schema(view, template, acc)

  defp answer_schema(%{body: {:call, {module, fun}, inner}}, acc) do
    {outer, acc} = Typespec.return_schema(module, fun, acc)
    {inner_schema, acc} = inner_schema(inner, acc)
    {Typespec.fill(outer, inner_schema, acc), acc}
  end

  defp inner_schema(nil, acc), do: {nil, acc}

  defp inner_schema({:list, call}, acc) do
    {items, acc} = inner_schema(call, acc)
    {items && %{type: "array", items: items}, acc}
  end

  defp inner_schema({module, fun}, acc), do: Typespec.return_schema(module, fun, acc)

  defp put_typed({status, group, schemas}, responses) do
    schema =
      if match?([_], Enum.uniq(schemas)), do: hd(schemas), else: %{oneOf: Enum.uniq(schemas)}

    headers = group |> Enum.flat_map(& &1.headers) |> Enum.uniq()

    Map.put(
      responses,
      status,
      %{description: describe_status(status), content: json_body(schema)}
      |> with_headers(headers)
    )
  end

  defp with_headers(response, []), do: response

  defp with_headers(response, headers),
    do: Map.put(response, :headers, Map.new(headers, &{&1, %{schema: %{type: "string"}}}))

  defp without_typed_success(responses, typed) do
    case Enum.any?(typed, fn {status, _, _} -> String.starts_with?(status, "2") end) do
      true -> Map.reject(responses, fn {status, _} -> String.starts_with?(status, "2") end)
      false -> responses
    end
  end

  defp authorized(op, nil, _opts), do: op
  defp authorized(op, declaration, opts), do: Auth.operation(op, declaration, opts)

  defp documented(op, controller, action) do
    case Docs.doc(controller, {:function, action, 2}) do
      nil ->
        op

      doc ->
        op
        |> Map.put_new(:summary, doc |> String.split("\n") |> hd())
        |> Map.put_new(:description, doc)
    end
  end

  defp controller_tags(router) do
    router.__routes__()
    |> Enum.map(& &1.plug)
    |> Enum.uniq()
    |> Enum.filter(&String.starts_with?(to_string(&1), "Elixir."))
    |> Enum.map(&%{name: tag(&1), description: Docs.moduledoc(&1)})
    |> Enum.reject(&is_nil(&1.description))
  end

  defp tag(controller),
    do: controller |> Docs.short_name() |> String.replace_suffix("Controller", "")

  defp write_all(files, spec) do
    json = Jason.encode_to_iodata!(spec, pretty: true)

    Enum.each(files, fn file ->
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, json)
    end)

    {:ok, map_size(spec.paths)}
  end

  defp routes(router),
    do: Enum.group_by(router.__routes__(), &{openapi_path(&1.path), to_string(&1.verb)})

  defp infer_requests(spec, router) do
    routes = routes(router)

    Map.update!(spec, :paths, fn paths ->
      Map.new(paths, fn {path, ops} ->
        {path,
         Map.new(ops, fn {verb, op} ->
           {verb, infer_request(op, routes[{to_string(path), to_string(verb)}])}
         end)}
      end)
    end)
  end

  defp infer_request(op, nil), do: op
  defp infer_request(op, [route | _]), do: Requests.operation(op, route)

  defp declare_types(spec, router, error),
    do: Map.update!(spec, :paths, &declare_paths(&1, declarations(router), error))

  defp declare_paths(paths, declared, error) do
    Map.new(paths, fn {path, ops} ->
      {path,
       Map.new(ops, fn {verb, op} ->
         declared_op = declared[{to_string(path), to_string(verb)}] || %{}
         {verb, declare_operation(op, declared_op, error)}
       end)}
    end)
  end

  defp declarations(router) do
    for %{path: path, verb: verb, plug: plug, plug_opts: action} <- router.__routes__(),
        Code.ensure_loaded?(plug) and function_exported?(plug, :__openapi__, 0),
        into: %{},
        do: {{openapi_path(path), to_string(verb)}, Map.get(plug.__openapi__(), action, %{})}
  end

  defp openapi_path(path),
    do: String.replace(path, ~r{:[^/]+}, &("{" <> String.trim_leading(&1, ":") <> "}"))

  defp declare_operation(op, declared, error) do
    op
    |> declare_request(declared[:request])
    |> declare_parameters(declared[:parameters])
    |> Map.update(:responses, %{}, &declare_responses(&1, declared[:responses] || %{}, error))
  end

  defp declare_parameters(op, nil), do: op

  defp declare_parameters(op, params) do
    named = Enum.map(params, &{&1.name, to_string(&1.in)})

    Map.update(op, :parameters, params, fn found ->
      Enum.reject(found, &({&1.name, to_string(&1.in)} in named)) ++ params
    end)
  end

  defp declare_request(op, nil), do: op

  defp declare_request(op, schema),
    do: Map.put(op, :requestBody, %{required: true, content: json_body(schema)})

  defp declare_responses(responses, declared, error) do
    declared = Map.new(declared, fn {status, schema} -> {to_string(status), schema} end)

    declared
    |> Enum.reduce(without_inferred_success(responses, declared), fn {status, schema}, acc ->
      Map.update(
        acc,
        status,
        %{description: describe_status(status), content: json_body(schema)},
        &Map.put(&1, :content, json_body(schema))
      )
    end)
    |> Map.new(fn {status, response} ->
      {status, error_body(status, response, Map.has_key?(declared, status), error)}
    end)
  end

  defp describe_status("2" <> _), do: "Success"

  defp describe_status(status),
    do: status |> String.to_integer() |> Plug.Conn.Status.reason_phrase()

  defp without_inferred_success(responses, declared) do
    if Enum.any?(Map.keys(declared), &String.starts_with?(&1, "2")),
      do:
        Map.reject(responses, fn {status, _} ->
          String.starts_with?(status, "2") and not Map.has_key?(declared, status)
        end),
      else: responses
  end

  defp error_body("4" <> _ = _status, response, false, %{} = error),
    do: Map.put(response, :content, json_body(error))

  defp error_body(_status, response, _declared?, _error), do: response

  defp json_body(schema), do: %{"application/json" => %{schema: schema}}

  defp api_paths(paths),
    do: Map.filter(paths, fn {path, _ops} -> String.starts_with?(path, "/api") end)

  defp with_auth_tags(paths, _router, false, _scheme), do: paths

  defp with_auth_tags(paths, router, true, scheme) do
    tagged =
      for %{path: path, verb: verb, plug: plug} <- router.__routes__(),
          Code.ensure_loaded?(plug) and function_exported?(plug, :__auth_tags__, 0),
          not function_exported?(plug, :__auth__, 0),
          into: %{},
          do:
            {{String.replace(path, ~r{:[^/]+}, &("{" <> String.trim_leading(&1, ":") <> "}")),
              to_string(verb)}, plug.__auth_tags__()}

    Map.new(paths, fn {path, ops} ->
      {path,
       Map.new(ops, fn {verb, op} ->
         {verb, tag_operation(op, tagged[{to_string(path), to_string(verb)}], scheme)}
       end)}
    end)
  end

  defp tag_operation(op, nil, _scheme), do: op

  defp tag_operation(op, tags, scheme) do
    access = "Requires access: " <> Enum.join(tags, ", ")

    op
    |> Map.put(:security, [%{scheme => tags}])
    |> Map.update(:description, access, &(&1 <> ". " <> access))
  end

  defp router(app) do
    Application.load(app)

    app
    |> Application.spec(:modules)
    |> List.wrap()
    |> Enum.find(&(Code.ensure_loaded?(&1) and function_exported?(&1, :__routes__, 0)))
  end

  defp title(app), do: app |> Atom.to_string() |> Macro.camelize() |> Kernel.<>(" API")

  defp outputs(app) do
    file = ImmSpecNSwag.spec_path(app)
    source = Path.join((Mix.Project.apps_paths() || %{})[app] || File.cwd!(), file)
    build = Path.join([Mix.Project.build_path(), "lib", Atom.to_string(app), file])
    Enum.uniq([source, build])
  end
end
