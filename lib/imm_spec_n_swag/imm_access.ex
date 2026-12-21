defmodule ImmSpecNSwag.ImmAccess do
  @moduledoc """
  The ImmutableStack `RequireAccess` vocabulary for `@auth`: access tags and groups, the owner
  of the data, and the role in the account. Set it as config `:scopes` so only `access:` names
  become a route's OpenAPI scopes.

  ## Examples

      config :imm_spec_n_swag, scopes: ImmSpecNSwag.ImmAccess

      ImmSpecNSwag.ImmAccess.scopes(access: [tag: "notes:read"], owner: [account: :current])
      # => ["tag:notes:read"]
  """

  @typedoc "Where the owner of the data is found, as `RequireAccess`'s `through:` names it."
  @type owner_source ::
          {module(), atom() | [atom()]} | {:param, String.t()} | atom() | :current | :list

  @type owner :: [account: owner_source(), member: owner_source()]

  @typedoc "`RequireAccess` options: tag or group names, or tag:/group:/tags:/groups: lists."
  @type access :: [String.t() | atom()] | keyword()

  @type role :: :member | :admin | :owner

  @type requirement :: [access: access(), owner: owner(), role: role(), filter: :access]

  @doc "The scopes of a `RequireAccess` declaration: its access tag and group names."
  @spec scopes(requirement()) :: [String.t()]
  def scopes(declaration),
    do: declaration |> Keyword.get(:access, []) |> Enum.map(&name/1)

  defp name({kind, name}) when kind in [:tag, :group], do: "#{kind}:#{name}"
  defp name(name), do: to_string(name)
end
