defmodule ImmSpecNSwag.Source do
  @moduledoc """
  Parses a compiled module's source into what `ImmSpecNSwag.Requests` and
  `ImmSpecNSwag.Responses` read: its functions' clauses, aliases and module attributes.

  ## Examples

      source = ImmSpecNSwag.Source.of(MyAppWeb.PostController)
      source.defs[:create]
      # => [%{args: [conn, params], guards: [], body: ast}]
  """

  @typedoc "One function clause: its argument patterns, guards, body and the blocks after it (rescue, else, ...)."
  @type clause :: %{
          args: [Macro.t()],
          guards: [Macro.t()],
          body: Macro.t(),
          handlers: [Macro.t()]
        }

  @typedoc "A parsed module."
  @type t :: %{
          module: module(),
          defs: %{atom() => [clause()]},
          aliases: %{atom() => module()},
          attrs: %{atom() => Macro.t()}
        }

  @doc "The parsed source of a project module, or nil for any other: a dependency's is never parsed."
  @spec of(module()) :: t() | nil
  def of(module) do
    case module |> path() |> Path.split() |> Enum.member?("deps") do
      true -> nil
      false -> parse(module)
    end
  end

  @doc "The parsed source of any module, or nil when there is none to read."
  @spec parse(module()) :: t() | nil
  def parse(module) do
    with {:ok, code} <- module |> path() |> File.read(),
         {:ok, ast} <- Code.string_to_quoted(code) do
      ast = module_ast(ast, module)
      %{module: module, defs: definitions(ast), aliases: aliases(ast), attrs: attributes(ast)}
    else
      _ -> nil
    end
  end

  defp path(module) do
    case Code.ensure_loaded?(module) do
      true -> to_string(module.module_info(:compile)[:source])
      false -> ""
    end
  end

  @doc "The module an alias's parts name, through the source's aliases."
  @spec resolve([atom()], %{atom() => module()}) :: module()
  def resolve([first | rest], aliases), do: Module.concat([Map.get(aliases, first, first) | rest])

  @doc "The clauses a call with this many arguments can reach, default arguments included."
  @spec clauses(t(), atom(), arity()) :: [clause()]
  def clauses(source, name, arity) do
    source.defs
    |> Map.get(name, [])
    |> Enum.filter(fn %{args: args} ->
      arity in (length(args) - Enum.count(args, &match?({:\\, _, _}, &1)))..length(args)
    end)
  end

  @doc "A list written out in the source (a list, ~w, an attribute, or those joined by ++), or nil."
  @spec list(Macro.t(), t()) :: [atom() | String.t()] | nil
  def list({:@, _, [{name, _, _}]}, source), do: source.attrs |> Map.get(name) |> list(source)

  def list({:++, _, [left, right]}, source) do
    case {list(left, source), list(right, source)} do
      {left, right} when is_list(left) and is_list(right) -> left ++ right
      _ -> nil
    end
  end

  def list({:sigil_w, _, [{:<<>>, _, [words]}, modifiers]}, _source) when is_binary(words) do
    case modifiers do
      ~c"a" -> words |> String.split() |> Enum.map(&String.to_atom/1)
      _ -> String.split(words)
    end
  end

  def list(values, _source) when is_list(values),
    do: if(Enum.all?(values, &(is_atom(&1) or is_binary(&1))), do: values)

  def list(_expression, _source), do: nil

  defp module_ast(ast, module) do
    {_, found} =
      Macro.prewalk(ast, nil, fn
        {:defmodule, _, [{:__aliases__, _, parts}, [do: body]]} = node, nil ->
          {node, if(Module.concat(parts) == module, do: body)}

        node, found ->
          {node, found}
      end)

    found || ast
  end

  defp definitions(ast) do
    {_, defs} =
      Macro.prewalk(ast, %{}, fn
        {kind, _, [head, [{:do, body} | handlers]]} = node, acc when kind in [:def, :defp] ->
          {name, args, guards} = head(head)

          clause = %{
            args: args,
            guards: guards,
            body: body,
            handlers: Keyword.values(handlers)
          }

          {node, Map.update(acc, name, [clause], &(&1 ++ [clause]))}

        node, acc ->
          {node, acc}
      end)

    defs
  end

  defp head({:when, _, [head | guards]}) do
    {name, args, _guards} = head(head)
    {name, args, guards}
  end

  defp head({name, _, args}) when is_list(args), do: {name, args, []}
  defp head({name, _, _no_args}), do: {name, [], []}

  defp aliases(ast) do
    {_, found} =
      Macro.prewalk(ast, %{}, fn
        {:alias, _, [{:__aliases__, _, parts}, [as: {:__aliases__, _, [name]}]]} = node, acc ->
          {node, Map.put(acc, name, Module.concat(parts))}

        {:alias, _, [{:__aliases__, _, parts} | _]} = node, acc ->
          {node, Map.put(acc, List.last(parts), Module.concat(parts))}

        {:alias, _, [{{:., _, [{:__aliases__, _, base}, :{}]}, _, names}]} = node, acc ->
          {node, Enum.reduce(names, acc, &put_alias(&1, base, &2))}

        node, acc ->
          {node, acc}
      end)

    found
  end

  defp put_alias({:__aliases__, _, parts}, base, acc),
    do: Map.put(acc, List.last(parts), Module.concat(base ++ parts))

  defp put_alias(_name, _base, acc), do: acc

  defp attributes(ast) do
    {_, found} =
      Macro.prewalk(ast, %{}, fn
        {:@, _, [{name, _, [value]}]} = node, acc -> {node, Map.put_new(acc, name, value)}
        node, acc -> {node, acc}
      end)

    found
  end
end
