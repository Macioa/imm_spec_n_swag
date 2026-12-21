defmodule ImmSpecNSwag.Requests do
  @moduledoc """
  Finds what each controller action reads from the request, from the source of the controller and
  of the project's functions it hands its params or conn to, so no route lists its own params:

    * param keys: `%{"email" => email}` in a function head or match, `params["code"]`,
      `Map.get/fetch/take(params, ...)`, and the fields a changeset casts them to
    * request headers: `get_req_header(conn, "origin")`
    * paging, through config `:pager` (`{module, fun}`; the module has `page_opts/0` and
      `page_params/0`), and field filters, through config `:schema_filter` (`{module, fun}`
      called as `fun.(params, Schema)`)

  `operation/2` puts them on an OpenAPI operation: GET and DELETE params as query parameters,
  the others as body fields. A key is required when every clause of the action needs it; a cast
  field is when the changeset requires it and the row has no value yet (a POST, or a virtual field). The Authorization
  header is left to the security scheme, as OpenAPI ignores it as a parameter.

  Types come from the schema a param is cast to or a guard (`when is_boolean(on)`), else string.
  A controller's __openapi__/0 overrides what is found here.

  ## Examples

      ImmSpecNSwag.Requests.of(MyAppWeb.PostController, :index).reads
      # => [%{in: :params, path: ["page"], required: false, schema: %{type: "integer", ...}}, ...]
  """

  alias ImmSpecNSwag.Source

  @typedoc """
  One key the action reads: where from, its path (nested keys follow their parent), whether the
  request must have it (`:create`: only when creating a row) and its schema, when known.
  """
  @type read :: %{
          in: :params | :query | :header,
          path: [String.t()],
          required: boolean() | :create,
          schema: map() | nil
        }

  @root %{in: :params, at: [], only: nil, drop: []}
  @conn_params %{params: :params, body_params: :params, query_params: :query}
  @lookups [:get, :get_lazy, :fetch, :fetch!, :has_key?, :pop]
  @branches [:cond, :fn, :for, :try, :&, :receive]
  @guards %{
    is_binary: %{type: "string"},
    is_integer: %{type: "integer"},
    is_number: %{type: "number"},
    is_boolean: %{type: "boolean"},
    is_map: %{type: "object"},
    is_list: %{type: "array", items: %{}}
  }
  @max_depth 8

  @doc "What the action reads, and whether it also takes a list of rows as the body."
  @spec of(module(), atom()) :: %{reads: [read()], list: boolean()}
  def of(controller, action) do
    case Source.of(controller) do
      nil ->
        %{reads: [], list: false}

      source ->
        clauses = Source.clauses(source, action, 2)
        roles = [[:conn], [@root]]

        %{
          reads: clauses |> Enum.reject(&ignores_params?/1) |> visit(roles, source, action, []),
          list: Enum.any?(clauses, &list_clause?(&1, roles))
        }
    end
  end

  @doc "Puts what the routed action reads on its operation, as parameters and body fields."
  @spec operation(map(), map()) :: map()
  def operation(op, %{plug: controller, plug_opts: action, path: path, verb: verb}) do
    %{reads: reads, list: list?} = of(controller, action)
    in_path = for ":" <> name <- String.split(path, "/"), do: name

    {headers, params} =
      reads
      |> Enum.reject(&(&1.in != :header and hd(&1.path) in in_path))
      |> Enum.split_with(&(&1.in == :header))

    {query, body} = Enum.split_with(params, &(&1.in == :query or verb in [:get, :delete]))

    op
    |> put_parameters(query_parameters(query, list?) ++ header_parameters(headers))
    |> put_body(body, verb, list? and in_path == [])
  end

  defp query_parameters(reads, optional?) do
    for %{path: [name], required: required, schema: schema} <- reads,
        do: parameter(name, "query", required == true and not optional?, schema)
  end

  defp header_parameters(reads) do
    for %{path: [name]} <- reads,
        name != "authorization",
        do: parameter(name, "header", false, nil)
  end

  defp parameter(name, place, required, schema),
    do: %{name: name, in: place, required: required, schema: schema || %{type: "string"}}

  defp put_parameters(op, []), do: op
  defp put_parameters(op, found), do: Map.update(op, :parameters, found, &(&1 ++ found))

  defp put_body(op, [], _verb, _list?), do: op

  defp put_body(op, reads, verb, list?) do
    body = %{required: true, content: %{"application/json" => %{schema: object(reads, [], verb)}}}

    Map.put(
      op,
      :requestBody,
      if(list?, do: Map.put(body, :description, "One object, or a list of them."), else: body)
    )
  end

  defp object(reads, at, verb) do
    fields = Enum.filter(reads, &(Enum.drop(&1.path, -1) == at))

    required =
      for %{path: path, required: kind} <- fields, required?(kind, verb), do: List.last(path)

    schema = %{
      type: "object",
      properties: Map.new(fields, &{List.last(&1.path), field(&1, reads, verb)})
    }

    if required == [], do: schema, else: Map.put(schema, :required, Enum.sort(required))
  end

  defp field(%{path: path, schema: schema}, reads, verb) do
    case Enum.any?(reads, &(Enum.drop(&1.path, -1) == path)) do
      true -> object(reads, path, verb)
      false -> schema || %{type: "string"}
    end
  end

  defp required?(:create, verb), do: verb == :post
  defp required?(required, _verb), do: required

  defp visit(clauses, roles, source, fun, seen) do
    context = %{
      source: source,
      fun: fun,
      seen: seen,
      pager: ImmSpecNSwag.get(:pager),
      schema_filter: ImmSpecNSwag.get(:schema_filter)
    }

    clauses
    |> Enum.reject(&list_clause?(&1, roles))
    |> Enum.map(fn clause ->
      {env, head} = bind_all(clause.args, roles, %{})
      {_value, _env, body} = eval(clause.body, env, context)
      typed = if seen == [], do: guard_types(clause.guards, env), else: []
      merge(typed ++ head ++ body)
    end)
    |> agree()
  end

  defp agree(clauses) do
    clauses
    |> Enum.concat()
    |> merge()
    |> Enum.map(&%{&1 | required: weakest(for reads <- clauses, do: required_in(reads, &1))})
  end

  defp required_in(reads, %{in: place, path: path}),
    do: Enum.find_value(reads, false, &(&1.in == place and &1.path == path and &1.required))

  defp weakest(required) do
    cond do
      false in required -> false
      :create in required -> :create
      true -> true
    end
  end

  defp merge(reads) do
    reads
    |> Enum.group_by(&{&1.in, &1.path})
    |> Enum.map(fn {_key, [first | _] = same} ->
      kinds = Enum.map(same, & &1.required)

      %{
        first
        | required: Enum.find([true, :create], false, &(&1 in kinds)),
          schema: Enum.find_value(same, & &1.schema)
      }
    end)
  end

  defp optional(reads), do: Enum.map(reads, &%{&1 | required: false})

  defp ignores_params?(%{args: [_conn, {name, _, context}]})
       when is_atom(name) and is_atom(context),
       do: name |> Atom.to_string() |> String.starts_with?("_")

  defp ignores_params?(_clause), do: false

  defp list_clause?(%{args: args, guards: guards}, roles) do
    {env, _reads} = bind_all(args, roles, %{})

    guards
    |> guarded()
    |> Enum.any?(fn {guard, name} ->
      guard == :is_list and Enum.any?(params(env[name]), &(&1.at == []))
    end)
  end

  defp guarded(guards) do
    for {guard, _, [{name, _, context}]} when is_map_key(@guards, guard) and is_atom(context) <-
          Macro.prewalker(guards),
        do: {guard, name}
  end

  defp guard_types(guards, env) do
    for {guard, name} <- guarded(guards), %{at: [_ | _]} = role <- params(env[name]) do
      %{in: role.in, path: role.at, required: false, schema: @guards[guard]}
    end
  end

  defp roles(value) when is_list(value), do: value
  defp roles(_value), do: []

  defp params(value), do: value |> roles() |> Enum.filter(&is_map/1)

  defp bind_all(patterns, values, env) do
    patterns
    |> Enum.zip(values)
    |> Enum.reduce({env, []}, fn {pattern, value}, {env, reads} ->
      {env, found} = bind(pattern, value, env)
      {env, reads ++ found}
    end)
  end

  defp bind({:\\, _, [pattern, _default]}, value, env), do: bind(pattern, value, env)
  defp bind({:=, _, [left, right]}, value, env), do: bind_all([left, right], [value, value], env)
  defp bind({:when, _, [pattern | _guards]}, value, env), do: bind(pattern, value, env)
  defp bind({:%, _, [_struct, map]}, value, env), do: bind(map, value, env)

  defp bind({:%{}, _, pairs}, value, env) do
    Enum.reduce(pairs, {env, []}, fn {key, pattern}, {env, reads} ->
      {inner, found} = lookup(value, key, true)
      {env, nested} = bind(pattern, inner, env)
      {env, reads ++ Enum.map(found, &%{&1 | schema: matched(pattern)}) ++ nested}
    end)
  end

  defp bind({left, right}, value, env), do: bind_all([left, right], parts(value, 2), env)

  defp bind({:{}, _, patterns}, value, env),
    do: bind_all(patterns, parts(value, length(patterns)), env)

  defp bind({name, _, context}, value, env) when is_atom(name) and is_atom(context),
    do: {Map.put(env, name, value), []}

  defp bind(_pattern, _value, env), do: {env, []}

  defp matched({:%{}, _, _}), do: @guards.is_map
  defp matched({:=, _, [left, right]}), do: matched(left) || matched(right)
  defp matched(_pattern), do: nil

  defp parts({:tuple, values}, _size), do: values
  defp parts(_value, size), do: List.duplicate([], size)

  defp lookup(value, key, required) when is_binary(key) do
    open = value |> params() |> Enum.filter(&open?(&1, key))
    required = required and match?([_], roles(value))

    {Enum.map(open, &%{@root | in: &1.in, at: &1.at ++ [key]}),
     Enum.map(open, &%{in: &1.in, path: &1.at ++ [key], required: required, schema: nil})}
  end

  defp lookup(value, key, _required) when is_map_key(@conn_params, key) do
    case :conn in roles(value) do
      true -> {[%{@root | in: @conn_params[key]}], []}
      false -> {[], []}
    end
  end

  defp lookup(_value, _key, _required), do: {[], []}

  defp open?(%{only: only, drop: drop}, key), do: (only == nil or key in only) and key not in drop

  defp eval({:__block__, _, lines}, env, context) do
    Enum.reduce(lines, {[], env, []}, fn line, {_value, env, reads} ->
      {value, env, found} = eval(line, env, context)
      {value, env, reads ++ found}
    end)
  end

  defp eval({operator, _, [pattern, expression]}, env, context) when operator in [:=, :<-] do
    {value, env, reads} = eval(expression, env, context)
    {env, found} = bind(pattern, value, env)
    {value, env, reads ++ found}
  end

  defp eval({:|>, _, _} = pipe, env, context) do
    [{first, _} | calls] = Macro.unpipe(pipe)

    calls
    |> Enum.reduce(first, fn {call, position}, piped -> Macro.pipe(piped, call, position) end)
    |> eval(env, context)
  end

  defp eval({:case, _, [subject, [do: clauses]]}, env, context) do
    {value, env, reads} = eval(subject, env, context)
    {result, found} = branches(clauses, value, env, context)
    {result, env, reads ++ found}
  end

  defp eval({:with, _, parts}, env, context) do
    {steps, [blocks]} = Enum.split(parts, -1)
    {_value, inner, reads} = eval({:__block__, [], steps}, env, context)
    {value, _inner, found} = eval(blocks[:do], inner, context)
    {_result, refused} = branches(blocks[:else] || [], [], env, context)
    {value, env, reads ++ found ++ refused}
  end

  defp eval({operator, _, [left, right]}, env, context) when operator in [:||, :&&, :or, :and] do
    {first, env, reads} = eval(left, env, context)
    {second, _env, found} = eval(right, env, context)
    {roles(first) ++ roles(second), env, reads ++ optional(found)}
  end

  defp eval({branch, _, [subject, blocks]}, env, context) when branch in [:if, :unless] do
    {_value, env, reads} = eval(subject, env, context)
    {values, found} = blocks |> Keyword.values() |> each(env, context)
    {Enum.flat_map(values, &roles/1), env, reads ++ optional(found)}
  end

  defp eval({branch, _, parts}, env, context) when branch in @branches do
    {_values, reads} = each(parts, env, context)
    {[], env, optional(reads)}
  end

  defp eval({:->, _, [patterns, body]}, env, context) do
    {_values, reads} = each(patterns ++ [body], env, context)
    {[], env, reads}
  end

  defp eval({:%{}, _, [{:|, _, [base, changes]}]}, env, context) do
    {value, _env, reads} = eval(base, env, context)
    {_values, found} = changes |> Enum.map(&elem(&1, 1)) |> each(env, context)
    {value, env, reads ++ found}
  end

  defp eval({:%{}, _, pairs}, env, context) do
    {_values, reads} = pairs |> Enum.map(&elem(&1, 1)) |> each(env, context)
    {[], env, reads}
  end

  defp eval({:{}, _, parts}, env, context), do: tuple(parts, env, context)

  defp eval({{:., _, [Access, :get]}, _, [subject, key]}, env, context),
    do: look_up(subject, key, env, context)

  defp eval({{:., _, [{:__aliases__, _, parts}, fun]}, _, args}, env, context),
    do: call({Source.resolve(parts, context.source.aliases), fun}, args, env, context)

  defp eval({{:., _, [{:__MODULE__, _, _}, fun]}, _, args}, env, context),
    do: call({context.source.module, fun}, args, env, context)

  defp eval({{:., _, [subject, field]}, _, []}, env, context) when is_atom(field) do
    {value, env, reads} = eval(subject, env, context)
    {inner, _found} = lookup(value, field, false)
    {inner, env, reads}
  end

  defp eval({name, _, context}, env, _context) when is_atom(name) and is_atom(context),
    do: {Map.get(env, name, []), env, []}

  defp eval({name, _, args}, env, context) when is_atom(name) and is_list(args),
    do: call({nil, name}, args, env, context)

  defp eval({called, _, args}, env, context) when is_list(args),
    do: eval([called | args], env, context)

  defp eval({left, right}, env, context), do: tuple([left, right], env, context)

  defp eval(values, env, context) when is_list(values) do
    {_values, reads} = each(values, env, context)
    {[], env, reads}
  end

  defp eval(_literal, env, _context), do: {[], env, []}

  defp tuple(parts, env, context) do
    {values, reads} = each(parts, env, context)
    {{:tuple, values}, env, reads}
  end

  defp each(expressions, env, context) do
    Enum.map_reduce(expressions, [], fn expression, reads ->
      {value, _env, found} = eval(expression, env, context)
      {value, reads ++ found}
    end)
  end

  defp branches(clauses, value, env, context) do
    {values, reads} =
      Enum.map_reduce(clauses, [], fn {:->, _, [[pattern], body]}, reads ->
        {env, found} = bind(pattern, value, env)
        {result, _env, nested} = eval(body, env, context)
        {result, reads ++ found ++ nested}
      end)

    {Enum.flat_map(values, &roles/1), optional(reads)}
  end

  defp look_up(subject, key, env, context, required \\ false) do
    {value, env, reads} = eval(subject, env, context)
    {inner, found} = lookup(value, key, required)
    {inner, env, reads ++ found}
  end

  defp call({_module, :get_req_header}, [conn, name], env, context) when is_binary(name) do
    {_value, env, reads} = eval(conn, env, context)
    {[], env, reads ++ [%{in: :header, path: [name], required: false, schema: nil}]}
  end

  defp call({module, lookup}, [subject, key | _], env, context)
       when module != nil and lookup in @lookups and is_binary(key),
       do: look_up(subject, key, env, context, lookup == :fetch!)

  defp call({module, :get}, [subject, :id], env, context) when module not in [nil, Map, Keyword],
    do: look_up(subject, "id", env, context, true)

  defp call({Map, :take}, [subject, keys], env, context) do
    {value, env, reads} = eval(subject, env, context)

    case Source.list(keys, context.source) do
      nil ->
        {value, env, reads}

      keys ->
        found =
          keys |> Enum.filter(&is_binary/1) |> Enum.flat_map(&elem(lookup(value, &1, false), 1))

        {Enum.map(params(value), &%{&1 | only: keys}), env, reads ++ found}
    end
  end

  defp call({Map, change}, [subject, keys | rest], env, context)
       when change in [:drop, :delete, :put, :put_new, :merge] do
    {value, env, reads} = eval(subject, env, context)
    {_values, found} = each([keys | rest], env, context)
    set = set_keys(keys, context)
    {Enum.map(params(value), &%{&1 | drop: &1.drop ++ set}), env, reads ++ found}
  end

  defp call({pager, split}, [subject], env, %{pager: {pager, split}} = context) do
    {value, env, reads} = eval(subject, env, context)
    rest = Enum.map(params(value), &%{&1 | drop: &1.drop ++ pager.page_opts()})

    paging =
      for %{in: place, at: at} <- params(value), {name, schema} <- pager.page_params() do
        %{in: place, path: at ++ [name], required: false, schema: schema}
      end

    {{:tuple, [rest, []]}, env, reads ++ paging}
  end

  defp call(
         {filter, by},
         [subject, {:__aliases__, _, parts}],
         env,
         %{schema_filter: {filter, by}} = context
       ) do
    {value, env, reads} = eval(subject, env, context)
    schema = Source.resolve(parts, context.source.aliases)
    {[], env, reads ++ cast_fields(value, schema, filter_fields(schema), [])}
  end

  defp call({module, :cast}, [subject, given, fields | _], env, context)
       when module in [nil, Ecto.Changeset] do
    {_struct, env, reads} = eval(subject, env, context)
    {value, env, found} = eval(given, env, context)
    schema = struct_module(subject, context) || context.source.module
    fields = fields |> Source.list(context.source) |> List.wrap() |> Enum.filter(&is_atom/1)
    cast = cast_fields(value, schema, fields, validated(:validate_required, context))
    {[], env, reads ++ found ++ cast ++ confirmations(value, fields, context)}
  end

  defp call(target, args, env, context) do
    {values, reads} = each(args, env, context)
    result = if List.first(values) == [:conn], do: [:conn], else: []
    {result, env, reads ++ follow(target, values, context)}
  end

  defp follow({module, fun}, values, %{source: source, seen: seen}) do
    key = {module || source.module, fun, values}

    with true <- Enum.any?(values, &(roles(&1) != [])),
         true <- key not in seen and length(seen) < @max_depth,
         %{} = target <- if(module, do: Source.of(module), else: source) do
      target |> Source.clauses(fun, length(values)) |> visit(values, target, fun, [key | seen])
    else
      _ -> []
    end
  end

  defp set_keys({:%{}, _, pairs}, _context),
    do: for({key, _value} when is_binary(key) <- pairs, do: key)

  defp set_keys(key, _context) when is_binary(key), do: [key]

  defp set_keys(keys, context),
    do: keys |> Source.list(context.source) |> List.wrap() |> Enum.filter(&is_binary/1)

  defp struct_module({:%, _, [{:__aliases__, _, parts}, _fields]}, context),
    do: Source.resolve(parts, context.source.aliases)

  defp struct_module(_expression, _context), do: nil

  defp cast_fields(value, schema, fields, required) do
    for %{in: place, at: at} = role <- params(value),
        ecto_schema?(schema),
        field <- fields,
        name = Atom.to_string(field),
        open?(role, name) do
      %{
        in: place,
        path: at ++ [name],
        required: match?([_], params(value)) and field in required and needed(schema, field),
        schema: field_schema(schema, field)
      }
    end
  end

  defp needed(schema, field), do: schema.__schema__(:type, field) == nil or :create

  defp confirmations(value, fields, context) do
    for %{in: place, at: at} = role <- params(value),
        field <- validated(:validate_confirmation, context),
        field in fields,
        name = "#{field}_confirmation",
        open?(role, name),
        do: %{in: place, path: at ++ [name], required: false, schema: nil}
  end

  defp ecto_schema?(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :__schema__, 2)

  @doc "The fields of an Ecto schema a list route can filter by: its non-redacted scalar fields."
  @spec filter_fields(module()) :: [atom()]
  def filter_fields(schema) do
    case ecto_schema?(schema) do
      true ->
        Enum.filter(
          schema.__schema__(:fields) -- schema.__schema__(:redact_fields),
          &(field_schema(schema, &1)[:type] not in [nil, "object", "array"])
        )

      false ->
        []
    end
  end

  defp field_schema(schema, field),
    do: type_schema(schema.__schema__(:type, field) || schema.__schema__(:virtual_type, field))

  defp type_schema({:parameterized, {Ecto.Embedded, %{cardinality: many, related: schema}}}) do
    fields = Map.new(schema.__schema__(:fields), &{&1, field_schema(schema, &1)})
    object = %{type: "object", properties: fields}
    if many == :many, do: %{type: "array", items: object}, else: object
  end

  defp type_schema(Ecto.UUID), do: %{type: "string", format: "uuid"}

  defp type_schema(type) do
    case PhoenixSpec.TypeMapping.to_openapi(type) do
      schema when schema == %{} -> custom_type_schema(type) || schema
      schema -> schema
    end
  end

  defp custom_type_schema(type) when is_atom(type) do
    case Code.ensure_loaded?(type) and function_exported?(type, :type, 0) do
      true -> type_schema(type.type())
      false -> nil
    end
  end

  defp custom_type_schema(_type), do: nil

  defp validated(check, %{source: source, fun: fun}) do
    for name <- reachable(source, [fun], []),
        %{body: body} <- Map.get(source.defs, name, []),
        {^check, _, args} when is_list(args) <- Macro.prewalker(body),
        field <- Enum.find_value(args, [], &named_fields(&1, source)),
        do: field
  end

  defp named_fields(field, _source) when is_atom(field), do: [field]

  defp named_fields(argument, source) do
    case Source.list(argument, source) do
      [_ | _] = fields -> fields
      _ -> nil
    end
  end

  defp reachable(_source, [], seen), do: seen

  defp reachable(source, [name | rest], seen) do
    case name in seen do
      true -> reachable(source, rest, seen)
      false -> reachable(source, called(source, name) ++ rest, [name | seen])
    end
  end

  defp called(source, name) do
    for %{body: body} <- Map.get(source.defs, name, []),
        {called, _, args} when is_atom(called) and is_list(args) <- Macro.prewalker(body),
        Map.has_key?(source.defs, called),
        do: called
  end
end
