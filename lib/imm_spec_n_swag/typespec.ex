defmodule ImmSpecNSwag.Typespec do
  @moduledoc """
  Turns compiled typespecs into OpenAPI 3.1 (JSON Schema) schemas, so the spec shows the
  `@type`s the JSON views, response bodies and error bodies declare. A type of a compiled module
  becomes a component named `<Module>.<type>`, referenced wherever another type uses it; well
  known remote types (String.t, Ecto.UUID.t, DateTime.t, ...) become their JSON form.

  ## Examples

      {schema, components} = ImmSpecNSwag.Typespec.return_schema(MyAppWeb.PostJSON, :show, %{})
      schema
      # => %{"$ref" => "#/components/schemas/PostJSON.show_response"}
  """

  alias ImmSpecNSwag.Docs

  @known %{
    {String, :t} => %{type: "string"},
    {Ecto.UUID, :t} => %{type: "string", format: "uuid"},
    {DateTime, :t} => %{type: "string", format: "date-time"},
    {NaiveDateTime, :t} => %{type: "string", format: "date-time"},
    {Date, :t} => %{type: "string", format: "date"},
    {Time, :t} => %{type: "string", format: "time"},
    {Decimal, :t} => %{type: "string", format: "decimal"}
  }

  @builtin %{
    integer: %{type: "integer"},
    non_neg_integer: %{type: "integer", minimum: 0},
    pos_integer: %{type: "integer", minimum: 1},
    neg_integer: %{type: "integer", maximum: -1},
    float: %{type: "number"},
    number: %{type: "number"},
    boolean: %{type: "boolean"},
    binary: %{type: "string"},
    bitstring: %{type: "string"},
    atom: %{type: "string"},
    module: %{type: "string"},
    term: %{},
    any: %{}
  }

  @typedoc "Component schemas by name, collected while converting."
  @type components :: %{String.t() => map()}

  @doc "The schema a function's @spec returns (its clauses' returns, as oneOf), or nil without a spec."
  @spec return_schema(module(), atom(), components()) :: {map() | nil, components()}
  def return_schema(module, fun, components) do
    case returns(module, fun) do
      [] -> {nil, components}
      types -> types |> Enum.map_reduce(components, &convert(&1, module, &2)) |> one_of()
    end
  end

  @doc "A component reference to `module`'s `type`, converting it (and what it uses) into components."
  @spec type_ref(module(), atom(), components()) :: {map(), components()}
  def type_ref(module, type, components) do
    name = component_name(module, type)

    case Map.has_key?(components, name) do
      true -> {ref(name), components}
      false -> define(module, type, name, components)
    end
  end

  @doc """
  Fills an untyped (term) value of a body with the type of what it wraps: `data/1`'s
  `%{data: term()}` given `Offers.describe/1`'s description becomes `%{data: description}`.
  A referenced body is inlined to be filled; without a wrapped type the body is unchanged.
  """
  @spec fill(map() | nil, map() | nil, components()) :: map() | nil
  def fill(outer, nil, _components), do: outer
  def fill(nil, _inner, _components), do: nil

  def fill(%{"$ref" => "#/components/schemas/" <> name} = outer, inner, components) do
    filled = fill(Map.get(components, name, %{}), inner, components)
    if filled == Map.get(components, name), do: outer, else: Map.delete(filled, :description)
  end

  def fill(%{properties: properties} = outer, inner, _components),
    do: %{
      outer
      | properties:
          Map.new(properties, fn {key, value} ->
            {key, if(value == %{}, do: inner, else: value)}
          end)
    }

  def fill(outer, _inner, _components), do: outer

  defp define(module, type, name, components) do
    case fetch_type(module, type) do
      nil ->
        {%{}, components}

      ast ->
        {schema, acc} = convert(ast, module, Map.put(components, name, %{}))
        {ref(name), Map.put(acc, name, with_doc(schema, module, type))}
    end
  end

  defp returns(module, fun) do
    case Code.Typespec.fetch_specs(module) do
      {:ok, specs} ->
        for {{^fun, _arity}, clauses} <- specs, clause <- clauses, do: spec_return(clause)

      :error ->
        []
    end
  end

  defp spec_return({:type, _, :fun, [_args, return]}), do: return
  defp spec_return({:type, _, :bounded_fun, [fun, _constraints]}), do: spec_return(fun)

  defp fetch_type(module, type) do
    with {:ok, types} <- Code.Typespec.fetch_types(module),
         {_kind, {^type, ast, []}} <- Enum.find(types, &named?(&1, type)) do
      ast
    else
      _ -> nil
    end
  end

  defp named?({kind, {name, _ast, []}}, type) when kind in [:type, :opaque], do: name == type
  defp named?(_type, _name), do: false

  defp with_doc(schema, module, type) do
    case Docs.doc(module, {:type, type, 0}) do
      nil -> schema
      doc -> Map.put(schema, :description, doc)
    end
  end

  defp convert({:ann_type, _, [_name, type]}, module, acc), do: convert(type, module, acc)
  defp convert({:paren_type, _, [type]}, module, acc), do: convert(type, module, acc)
  defp convert({:atom, _, nil}, _module, acc), do: {%{type: "null"}, acc}
  defp convert({:atom, _, value}, _module, acc) when is_boolean(value), do: {%{const: value}, acc}

  defp convert({:atom, _, value}, _module, acc),
    do: {%{type: "string", enum: [to_string(value)]}, acc}

  defp convert({:integer, _, value}, _module, acc), do: {%{const: value}, acc}
  defp convert({:type, _, :union, types}, module, acc), do: union(types, module, acc)
  defp convert({:type, _, :map, :any}, _module, acc), do: {%{type: "object"}, acc}
  defp convert({:type, _, :map, fields}, module, acc), do: object(fields, module, acc)
  defp convert({:type, _, nil, []}, _module, acc), do: {%{type: "null"}, acc}

  defp convert({:type, _, list, [item]}, module, acc) when list in [:list, :nonempty_list] do
    {items, acc} = convert(item, module, acc)
    {%{type: "array", items: items}, acc}
  end

  defp convert({:type, _, list, []}, _module, acc) when list in [:list, :nonempty_list],
    do: {%{type: "array"}, acc}

  defp convert({:type, _, :range, [{:integer, _, low}, {:integer, _, high}]}, _module, acc),
    do: {%{type: "integer", minimum: low, maximum: high}, acc}

  defp convert({:type, _, name, []}, _module, acc), do: {Map.get(@builtin, name, %{}), acc}

  defp convert({:remote_type, _, [{:atom, _, module}, {:atom, _, name}, []]}, _module, acc),
    do: remote(module, name, acc)

  defp convert({:user_type, _, name, []}, module, acc), do: type_ref(module, name, acc)
  defp convert(_type, _module, acc), do: {%{}, acc}

  defp remote(module, name, acc) do
    case Map.fetch(@known, {module, name}) do
      {:ok, schema} -> {schema, acc}
      :error -> type_ref(module, name, acc)
    end
  end

  defp union(types, module, acc) do
    {schemas, acc} = Enum.map_reduce(types, acc, &convert(&1, module, &2))

    case Enum.all?(schemas, &match?(%{type: "string", enum: _}, &1)) do
      true -> {%{type: "string", enum: Enum.flat_map(schemas, & &1.enum)}, acc}
      false -> {%{anyOf: Enum.uniq(schemas)}, acc}
    end
  end

  defp object(fields, module, acc) do
    {props, acc} = Enum.map_reduce(fields, acc, &field(&1, module, &2))

    {named, rest} = Enum.split_with(props, &match?({:prop, _, _, _}, &1))

    base =
      %{
        type: "object",
        properties: Map.new(named, fn {:prop, key, schema, _} -> {key, schema} end)
      }
      |> put_required(for {:prop, key, _, true} <- named, do: key)

    {put_additional(base, rest), acc}
  end

  defp field({:type, _, kind, [{:atom, _, :__struct__}, _]}, _module, acc)
       when kind in [:map_field_exact, :map_field_assoc],
       do: {:skip, acc}

  defp field({:type, _, kind, [{:atom, _, key}, value]}, module, acc)
       when kind in [:map_field_exact, :map_field_assoc] do
    {schema, acc} = convert(value, module, acc)
    {{:prop, to_string(key), schema, kind == :map_field_exact}, acc}
  end

  defp field({:type, _, _kind, [_key, value]}, module, acc) do
    {schema, acc} = convert(value, module, acc)
    {{:additional, schema}, acc}
  end

  defp put_required(schema, []), do: schema
  defp put_required(schema, required), do: Map.put(schema, :required, Enum.sort(required))

  defp put_additional(schema, rest) do
    case for {:additional, extra} <- rest, do: extra do
      [] -> schema
      [extra] -> Map.put(schema, :additionalProperties, extra)
      extras -> Map.put(schema, :additionalProperties, %{anyOf: extras})
    end
  end

  defp one_of({[schema], acc}), do: {schema, acc}
  defp one_of({schemas, acc}), do: {%{oneOf: Enum.uniq(schemas)}, acc}

  defp component_name(module, type), do: Docs.short_name(module) <> "." <> Atom.to_string(type)

  defp ref(name), do: %{"$ref" => "#/components/schemas/" <> name}
end
