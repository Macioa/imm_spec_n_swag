defmodule ImmSpecNSwag.Auth do
  @moduledoc """
  Shows each action's declared auth (`@auth`, collected into `__auth__/0` by
  `ImmSpecNSwag.DeclareAuth`) in the OpenAPI spec: `:public` routes need no sign-in
  (`security: []`), the others need the "auth" scheme with their access tags and groups as
  scopes, and the description says who may call them. The declaration itself is kept as
  `x-auth` for tools that read the spec.

  ## Examples

      ImmSpecNSwag.Auth.operation(%{}, [access: [:"notes:read"], owner: [account: :current]])
      # => %{security: [%{"auth" => ["notes:read"]}],
      #      description: "Requires access: notes:read. Owned by the signed-in user's current account.",
      #      "x-auth": %{access: ["notes:read"], owner: %{account: "current"}}}
  """

  alias ImmSpecNSwag.Docs

  @doc "The declared auth of every routed action: %{{controller, action} => declaration}."
  @spec declarations(module()) :: %{{module(), atom()} => term()}
  def declarations(router) do
    for %{plug: plug, plug_opts: action} <- router.__routes__(),
        Code.ensure_loaded?(plug) and function_exported?(plug, :__auth__, 0),
        Map.has_key?(plug.__auth__(), action),
        into: %{},
        do: {{plug, action}, plug.__auth__()[action]}
  end

  @doc """
  Puts a declaration's security, requirement text and x-auth on an OpenAPI operation.
  `:scheme` names the security scheme (config `:security_scheme`) and `:scopes` the module
  whose `scopes/1` gives a declaration's scopes (config `:scopes`). `:error` is the body schema of
  the 401 a signed-out caller gets and the 403 of a caller without the declared access or role;
  responses the action already documents are kept.
  """
  @spec operation(map(), term(), keyword()) :: map()
  def operation(op, declaration, opts \\ []) do
    scheme = Keyword.get_lazy(opts, :scheme, fn -> ImmSpecNSwag.get(:security_scheme) end)
    scopes = Keyword.get_lazy(opts, :scopes, fn -> ImmSpecNSwag.get(:scopes) end)

    op
    |> Map.put(:responses, op |> Map.get(:responses, %{}) |> refusals(declaration, opts[:error]))
    |> Map.put(:security, security(declaration, scheme, scopes))
    |> Map.put(:"x-auth", json(declaration))
    |> describe(requirement(declaration))
  end

  defp refusals(responses, :public, _error), do: responses

  defp refusals(responses, declaration, error) do
    responses
    |> Map.put_new("401", refusal("Unauthorized", error))
    |> then(
      &if(restricted?(declaration),
        do: Map.put_new(&1, "403", refusal("Forbidden", error)),
        else: &1
      )
    )
  end

  defp restricted?(:user), do: false

  defp restricted?(declaration),
    do: Enum.any?([:access, :scopes, :role], &Keyword.has_key?(declaration, &1))

  defp refusal(description, nil), do: %{description: description}

  defp refusal(description, error),
    do: %{description: description, content: %{"application/json" => %{schema: error}}}

  defp security(:public, _scheme, _scopes), do: []
  defp security(:user, scheme, _scopes), do: [%{scheme => []}]
  defp security(declaration, scheme, scopes), do: [%{scheme => scopes.scopes(declaration)}]

  @doc "A declaration's scopes: the names under its `:scopes` or `:access` key."
  @spec scopes(keyword()) :: [String.t()]
  def scopes(declaration),
    do:
      declaration
      |> Keyword.get_lazy(:scopes, fn -> Keyword.get(declaration, :access, []) end)
      |> Enum.map(&access_name/1)

  defp access_name({kind, name}) when kind in [:tag, :group], do: "#{kind}:#{name}"
  defp access_name(name), do: to_string(name)

  defp requirement(:public), do: "Public: no sign-in needed."
  defp requirement(:user), do: "Requires a signed-in user."

  defp requirement(declaration) do
    [
      access(Keyword.get(declaration, :access) || Keyword.get(declaration, :scopes)),
      role(Keyword.get(declaration, :role)),
      owner(Keyword.get(declaration, :owner)),
      filter(Keyword.get(declaration, :filter))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp access(nil), do: nil
  defp access(names), do: "Requires access: #{Enum.map_join(names, ", ", &access_name/1)}."

  defp role(nil), do: nil
  defp role(role), do: "Requires the #{role} role in the account."

  defp owner(nil), do: nil
  defp owner(owners), do: Enum.map_join(owners, " ", fn {kind, source} -> owned(kind, source) end)

  defp owned(kind, :current), do: "Owned by the signed-in user's current #{kind}."
  defp owned(kind, :list), do: "Lists only rows of the user's #{kind}s."
  defp owned(kind, :id), do: "The path id is the #{kind}."
  defp owned(kind, {:param, param}), do: "The #{kind} is the path's #{param}."

  defp owned(kind, {schema, field}),
    do: "The #{kind} is the #{Docs.short_name(schema)}'s #{field}."

  defp filter(nil), do: nil
  defp filter(by), do: "Results are filtered by #{by}."

  defp describe(op, text),
    do: Map.update(op, :description, text, fn existing -> existing <> "\n\n" <> text end)

  defp json(value) when is_atom(value) and not is_boolean(value) and not is_nil(value),
    do: Atom.to_string(value)

  defp json({schema, field})
       when is_atom(schema) and is_atom(field) and schema not in [:param, :tag, :group],
       do: Docs.short_name(schema) <> "." <> Atom.to_string(field)

  defp json({key, value}) when is_atom(key), do: %{key => json(value)}
  defp json({left, right}), do: [json(left), json(right)]

  defp json(list) when is_list(list) do
    case Keyword.keyword?(list) and list != [] do
      true -> Map.new(list, fn {key, value} -> {key, json(value)} end)
      false -> Enum.map(list, &json/1)
    end
  end

  defp json(value), do: value
end
