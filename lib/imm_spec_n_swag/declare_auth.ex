defmodule ImmSpecNSwag.DeclareAuth do
  @moduledoc """
  Declares who may call each controller action. Put `@auth` above an action's first clause; the
  declarations are kept in `__auth__/0` as `%{action => auth}`, for docs such as Swagger.

  `@auth` says what the route's pipeline and plugs already enforce. It does not enforce anything.

  | `@auth` | Who may call |
  | --- | --- |
  | `:public` | anyone |
  | `:user` | any signed-in user |
  | `scopes: ["read"]` | a user holding the read scope (any auth library) |
  | `access: ["x"]` | ImmutableStack: a user holding the tag or group x (`RequireAccess` options, see `ImmSpecNSwag.ImmAccess`) |
  | `access: [tag: :x], owner: [account: {Row, :account_id}]` | access held in the account that owns the row |
  | `owner: [account: :current]` | the selected account |
  | `owner: [account: :list], filter: :access` | every owner the user reaches; the action filters rows |
  | `role: :admin, owner: [account: {:param, "id"}]` | the account's admins, checked in the action |

  ## Examples

      defmodule MyAppWeb.NoteController do
        use MyAppWeb, :controller
        use ImmSpecNSwag.DeclareAuth

        @auth access: [tag: "notes:read"], owner: [account: {Note, :account_id}]
        def show(conn, %{"id" => id}), do: ...
      end

      MyAppWeb.NoteController.__auth__()
      # => %{show: [access: [tag: "notes:read"], owner: [account: {Note, :account_id}]]}
  """

  @typedoc """
  Any keyword list describing who may call: `scopes: ["read"]`, `role: :admin`, or the
  ImmutableStack `RequireAccess` options typed in `ImmSpecNSwag.ImmAccess.requirement/0`.
  """
  @type requirement :: keyword()

  @type t :: :public | :user | requirement()

  @doc false
  defmacro __using__(_opts) do
    quote do
      Module.register_attribute(__MODULE__, :auth, [])
      Module.register_attribute(__MODULE__, :auth_declared, accumulate: true)
      @on_definition ImmSpecNSwag.DeclareAuth
      @before_compile ImmSpecNSwag.DeclareAuth
    end
  end

  @doc false
  @spec __on_definition__(Macro.Env.t(), atom(), atom(), list(), list(), term()) :: :ok
  def __on_definition__(%{module: module}, :def, name, _args, _guards, _body),
    do: module |> Module.get_attribute(:auth) |> declare(module, name)

  def __on_definition__(_env, _kind, _name, _args, _guards, _body), do: :ok

  @doc false
  defmacro __before_compile__(%{module: module}) do
    declared = module |> Module.get_attribute(:auth_declared) |> Map.new()

    quote do
      @doc "Each action's declared auth requirement, from its `@auth`."
      @spec __auth__() :: %{atom() => ImmSpecNSwag.DeclareAuth.t()}
      def __auth__, do: unquote(Macro.escape(declared))
    end
  end

  @spec declare(t() | nil, module(), atom()) :: :ok
  defp declare(nil, _module, _name), do: :ok

  defp declare(auth, module, name) do
    Module.put_attribute(module, :auth_declared, {name, auth})
    Module.delete_attribute(module, :auth)
    :ok
  end
end
