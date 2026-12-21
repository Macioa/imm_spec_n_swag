if Code.ensure_loaded?(Ecto.Changeset) do
  defmodule ImmSpecNSwag.ImmErrorBody do
    @moduledoc """
    The typed JSON error bodies every API app answers with: one message, a changeset's errors,
    a batch of failed changesets, or a status detail.

    ## Examples

        ImmSpecNSwag.ImmErrorBody.error("Not authenticated")
        # => %{error: "Not authenticated"}
        ImmSpecNSwag.ImmErrorBody.field_errors(changeset)
        # => %{errors: %{email: ["has already been taken"]}}
    """
    alias Ecto.Changeset

    @typedoc "A changeset's changes plus a field => reason errors map."
    @type changeset_error :: %{
            required(:errors) => %{optional(atom()) => String.t()},
            optional(atom()) => term()
          }

    @typedoc "Errors for a batch whose changesets all failed."
    @type changesets_error :: %{errors: [changeset_error()]}

    @typedoc "Changeset messages by field, nested for embeds and associations."
    @type field_messages :: %{
            optional(atom()) => [String.t()] | field_messages() | [field_messages()]
          }

    @type field_errors :: %{errors: field_messages()}

    @typedoc "A status message, e.g. Not Found."
    @type detail_error :: %{errors: %{detail: String.t()}}

    @typedoc "A refusal or failure with one message."
    @type message_error :: %{error: String.t() | atom()}

    @typedoc "Every JSON error body an API app returns."
    @type t ::
            changeset_error()
            | changesets_error()
            | field_errors()
            | detail_error()
            | message_error()

    @doc "A one-message error body."
    @spec error(String.t() | atom()) :: message_error()
    def error(message), do: %{error: message}

    @doc "A status detail body, as the endpoint renders for 404.json."
    @spec detail(String.t()) :: detail_error()
    def detail(message), do: %{errors: %{detail: message}}

    @doc "A changeset's changes plus its errors as field => reason."
    @spec changeset(Changeset.t()) :: changeset_error()
    def changeset(%Changeset{changes: changes, errors: errors}),
      do:
        Map.put(
          changes,
          :errors,
          Map.new(errors, fn {field, {reason, _opts}} -> {field, reason} end)
        )

    @doc "The body for a batch whose changesets all failed."
    @spec changesets([Changeset.t()]) :: changesets_error()
    def changesets(changesets), do: %{errors: Enum.map(changesets, &changeset/1)}

    @doc "A changeset's messages by field, with their %{count}-style values filled in."
    @spec field_errors(Changeset.t()) :: field_errors()
    def field_errors(changeset),
      do: %{errors: Changeset.traverse_errors(changeset, &fill_message/1)}

    @spec fill_message({String.t(), keyword()}) :: String.t()
    defp fill_message({message, opts}),
      do:
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", option_text(value))
        end)

    @spec option_text(term()) :: String.t()
    defp option_text(value) when is_list(value), do: inspect(value)
    defp option_text(value), do: to_string(value)
  end
end
