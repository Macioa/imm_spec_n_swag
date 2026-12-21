defmodule ImmSpecNSwag.Fixtures.NoteJSON do
  @moduledoc "Renders notes."

  @type note :: %{id: integer(), title: String.t()}

  @doc "One note."
  @spec show(map()) :: %{data: note()}
  def show(%{note: note}), do: %{data: %{id: note.id, title: note.title}}
end

defmodule ImmSpecNSwag.Fixtures.Bodies do
  @moduledoc "Body helpers a controller sends with json/2."

  @spec status(String.t()) :: %{status: String.t()}
  def status(status), do: %{status: status}
end

defmodule ImmSpecNSwag.Fixtures.NoteController do
  @moduledoc "Notes."
  use Phoenix.Controller, formats: [:json]
  use ImmSpecNSwag.DeclareAuth

  alias ImmSpecNSwag.Fixtures.Bodies

  @doc "Shows a note."
  @auth scopes: ["notes:read"]
  def show(conn, %{"id" => id}) do
    conn
    |> put_view(json: ImmSpecNSwag.Fixtures.NoteJSON)
    |> render(:show, note: %{id: String.to_integer(id), title: "t"})
  end

  @auth :public
  def ping(conn, _params), do: conn |> put_status(:accepted) |> json(Bodies.status("ok"))

  @auth :user
  def mine(conn, _params), do: json(conn, %{})

  def undeclared(conn, _params), do: json(conn, %{})
end

defmodule ImmSpecNSwag.Fixtures.Tagged do
  @moduledoc "A schema with a custom Ecto type and a list field."
  use Ecto.Schema

  embedded_schema do
    field(:name, :string)
    field(:ref, Ecto.UUID)
    field(:labels, {:array, :string})
  end
end
