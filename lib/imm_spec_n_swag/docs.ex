defmodule ImmSpecNSwag.Docs do
  @moduledoc """
  Reads what the Swagger spec shows from compiled modules: their docs and short names.

  ## Examples

      ImmSpecNSwag.Docs.doc(MyAppWeb.PostController, {:function, :create, 2})
      # => "POST /api/post: creates a post."
      ImmSpecNSwag.Docs.short_name(MyAppWeb.PostJSON)
      # => "PostJSON"
  """

  @doc "The last segment of a module's name."
  @spec short_name(module()) :: String.t()
  def short_name(module), do: module |> Module.split() |> List.last()

  @doc "A module's @moduledoc, or nil when it has none."
  @spec moduledoc(module()) :: String.t() | nil
  def moduledoc(module) do
    case Code.fetch_docs(module) do
      {:docs_v1, _, _, _, %{"en" => doc}, _, _} -> doc
      _ -> nil
    end
  end

  @doc "The doc of one entry, e.g. `{:function, :create, 2}` or `{:type, :t, 0}`, or nil."
  @spec doc(module(), {atom(), atom(), arity()}) :: String.t() | nil
  def doc(module, entry) do
    with {:docs_v1, _, _, _, _, _, docs} <- Code.fetch_docs(module),
         {_, _, _, %{"en" => doc}, _} <- Enum.find(docs, &(elem(&1, 0) == entry)) do
      doc
    else
      _ -> nil
    end
  end
end
