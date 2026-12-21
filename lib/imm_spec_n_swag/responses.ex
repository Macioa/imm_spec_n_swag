defmodule ImmSpecNSwag.Responses do
  @moduledoc """
  Finds what each controller action answers with, from the controller's source: the view
  template it renders (`render(conn, :show, ...)`), or the body function it sends
  (`json(conn, ResponseBodies.status("sent"))`), the status set on the way (`put_status/2`)
  and the response headers it adds (`put_resp_header/3`). Local helpers the action calls are
  followed. The bodies' types then come from those functions' @specs (see
  `ImmSpecNSwag.Typespec`); a body built inline is left to PhoenixSpec.

  ## Examples

      ImmSpecNSwag.Responses.of(MyAppWeb.PostController, :create)
      # => [%{status: 201, body: {:render, MyAppWeb.PostJSON, :show}, headers: ["location"]}, ...]

  A body function given another typed call (`Offers.describe(account) |> ResponseBodies.data()`)
  records it as the inner call, whose type fills the outer body's untyped (term) value;
  `Enum.map(values, &Mod.fun/1)` records `Mod.fun`'s type as a list. A view set with
  `put_view(json: View)` replaces the controller's default view.
  """

  alias ImmSpecNSwag.Source

  @typedoc "One answer an action can send: its status, where its body's type is declared, its headers."
  @type answer :: %{
          status: pos_integer(),
          body:
            {:render, module(), atom()}
            | {:call, {module(), atom()}, inner()},
          headers: [String.t()]
        }

  @typedoc "The typed call a body function wraps: one value, or `Enum.map(values, &Mod.fun/1)` as a list."
  @type inner :: {module(), atom()} | {:list, {module(), atom()}} | nil

  @doc "Every typed answer the controller's action sends, as found in its source."
  @spec of(module(), atom()) :: [answer()]
  def of(controller, action) do
    case Source.parse(controller) do
      nil ->
        []

      %{defs: defs, aliases: aliases} ->
        aliases = Map.put(aliases, :__view__, view(controller))
        defs |> answers(action, aliases, controller, MapSet.new()) |> Enum.uniq()
    end
  end

  defp view(controller),
    do:
      controller
      |> inspect()
      |> String.replace_suffix("Controller", "JSON")
      |> then(&Module.concat([&1]))

  defp answers(defs, name, aliases, controller, seen) do
    case MapSet.member?(seen, name) do
      true ->
        []

      false ->
        defs
        |> Map.get(name, [])
        |> Enum.flat_map(&[&1.body | &1.handlers])
        |> walk(defs, aliases, controller, MapSet.put(seen, name))
    end
  end

  defp walk({:|>, _, _} = pipe, defs, aliases, controller, seen) do
    stages = pipe |> Macro.unpipe() |> Enum.map(&elem(&1, 0))
    locals = Enum.flat_map(stages, &local(&1, defs, aliases, controller, seen))
    chain(stages, aliases) ++ with_status(locals, Enum.find_value(stages, &status/1))
  end

  defp walk({name, _, args} = call, defs, aliases, controller, seen)
       when is_atom(name) and is_list(args) do
    case {name, Map.has_key?(defs, name)} do
      {answer, _} when answer in [:render, :json] ->
        chain([call], aliases)

      {_, true} ->
        local(call, defs, aliases, controller, seen) ++
          walk(args, defs, aliases, controller, seen)

      _ ->
        walk(args, defs, aliases, controller, seen)
    end
  end

  defp walk({left, _, right}, defs, aliases, controller, seen),
    do: walk([left, right], defs, aliases, controller, seen)

  defp walk({left, right}, defs, aliases, controller, seen),
    do: walk([left, right], defs, aliases, controller, seen)

  defp walk(nodes, defs, aliases, controller, seen) when is_list(nodes),
    do: Enum.flat_map(nodes, &walk(&1, defs, aliases, controller, seen))

  defp walk(_leaf, _defs, _aliases, _controller, _seen), do: []

  defp local({name, _, args}, defs, aliases, controller, seen)
       when is_atom(name) and is_list(args) do
    case {Map.has_key?(defs, name), Enum.find_value(args, &passed_status/1)} do
      {false, _} -> []
      {true, nil} -> answers(defs, name, aliases, controller, seen)
      {true, code} -> defs |> answers(name, aliases, controller, seen) |> with_status(code)
    end
  end

  defp local(_stage, _defs, _aliases, _controller, _seen), do: []

  defp with_status(answers, nil), do: answers
  defp with_status(answers, code), do: Enum.map(answers, &%{&1 | status: code})

  defp passed_status({:put_status, _, _} = call), do: status(call)

  defp passed_status({:|>, _, _} = pipe),
    do: pipe |> Macro.unpipe() |> Enum.find_value(&passed_status(elem(&1, 0)))

  defp passed_status(_arg), do: nil

  defp chain(calls, aliases) do
    aliases = with_view(aliases, Enum.find_value(calls, &put_view(&1, aliases)))
    status = Enum.find_value(calls, 200, &status/1)
    headers = for {:put_resp_header, _, args} <- calls, name = header_name(args), do: name

    for call <- calls,
        body = body(call, aliases),
        body != nil,
        do: %{status: status, body: body, headers: Enum.uniq(headers)}
  end

  defp with_view(aliases, nil), do: aliases
  defp with_view(aliases, view), do: Map.put(aliases, :__view__, view)

  defp put_view({:put_view, _, args}, aliases) do
    case List.last(args) do
      [json: {:__aliases__, _, parts}] -> Source.resolve(parts, aliases)
      {:__aliases__, _, parts} -> Source.resolve(parts, aliases)
      _ -> nil
    end
  end

  defp put_view(_call, _aliases), do: nil

  defp header_name([name, _value]) when is_binary(name), do: name
  defp header_name([_conn, name, _value]) when is_binary(name), do: name
  defp header_name(_args), do: nil

  defp status({:put_status, _, args}), do: args |> List.last() |> status_code()
  defp status(_call), do: nil

  defp status_code(code) when is_integer(code), do: code
  defp status_code(code) when is_atom(code), do: Plug.Conn.Status.code(code)
  defp status_code(_code), do: nil

  defp body({:render, _, args}, aliases) do
    case Enum.find(args, &is_atom/1) do
      nil -> nil
      template -> {:render, aliases.__view__, template}
    end
  end

  defp body({:json, _, args}, aliases), do: args |> List.last() |> body_call(aliases)
  defp body(_call, _aliases), do: nil

  defp body_call({:|>, _, _} = pipe, aliases) do
    stages = pipe |> Macro.unpipe() |> Enum.map(&elem(&1, 0)) |> Enum.reverse()

    case stages do
      [last, previous | _] -> last |> body_call(aliases) |> with_inner(remote(previous, aliases))
      [last] -> body_call(last, aliases)
    end
  end

  defp body_call({{:., _, [{:__aliases__, _, _}, _fun]}, _, args} = call, aliases),
    do: {:call, remote(call, aliases), args |> List.first() |> remote(aliases)}

  defp body_call(_expression, _aliases), do: nil

  defp with_inner({:call, outer, nil}, inner), do: {:call, outer, inner}
  defp with_inner(body, _inner), do: body

  defp remote({{:., _, [{:__aliases__, _, [:Enum]}, :map]}, _, args}, aliases),
    do: args |> List.last() |> captured(aliases)

  defp remote({{:., _, [{:__aliases__, _, parts}, fun]}, _, _args}, aliases),
    do: {Source.resolve(parts, aliases), fun}

  defp remote({:|>, _, _} = pipe, aliases),
    do: pipe |> Macro.unpipe() |> List.last() |> elem(0) |> remote(aliases)

  defp remote(_expression, _aliases), do: nil

  defp captured(
         {:&, _, [{:/, _, [{{:., _, [{:__aliases__, _, parts}, fun]}, _, _}, 1]}]},
         aliases
       ),
       do: {:list, {Source.resolve(parts, aliases), fun}}

  defp captured(_expression, _aliases), do: nil
end
