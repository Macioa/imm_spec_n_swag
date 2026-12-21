defmodule ImmSpecNSwagTest do
  use ExUnit.Case, async: false

  alias ImmSpecNSwag.{Auth, Docs, Headers, ImmAccess, Responses, Typespec}
  alias ImmSpecNSwag.Fixtures.{NoteController, NoteJSON}

  describe "config" do
    test "defaults, library config and per-app overrides" do
      assert ImmSpecNSwag.get(:security_scheme) == "auth"
      assert ImmSpecNSwag.enabled?(:auto_swagger)

      Application.put_env(:imm_spec_n_swag, :security_scheme, "bearer")
      Application.put_env(:some_app, :imm_spec_n_swag, security_scheme: "oauth")

      on_exit(fn ->
        Application.delete_env(:imm_spec_n_swag, :security_scheme)
        Application.delete_env(:some_app, :imm_spec_n_swag)
      end)

      assert ImmSpecNSwag.get(:security_scheme) == "bearer"
      assert ImmSpecNSwag.get(:security_scheme, :some_app) == "oauth"
    end
  end

  describe "DeclareAuth" do
    test "collects any auth vocabulary into __auth__/0" do
      assert NoteController.__auth__() == %{
               show: [scopes: ["notes:read"]],
               ping: :public,
               mine: :user
             }
    end
  end

  describe "Auth" do
    test "uses the configured scheme and the declaration's scopes" do
      op = Auth.operation(%{}, [scopes: ["notes:read"]], scheme: "bearer", scopes: Auth)
      assert op.security == [%{"bearer" => ["notes:read"]}]
      assert op.description =~ "notes:read"
      assert Auth.operation(%{}, :public).security == []
      assert Auth.operation(%{}, :user).security == [%{"auth" => []}]
    end

    test "documents the 401 of signed-out callers and the 403 of callers without access" do
      error = %{"$ref" => "#/components/schemas/Err.t"}
      op = %{responses: %{"200" => %{description: "Success"}, "403" => %{description: "Kept"}}}

      assert Auth.operation(op, :public, error: error).responses |> Map.keys() == ["200", "403"]

      user = Auth.operation(%{responses: %{}}, :user, error: error).responses
      assert user["401"].content["application/json"].schema == error
      refute Map.has_key?(user, "403")

      owned = Auth.operation(%{responses: %{}}, [owner: [account: :current]], error: error)
      refute Map.has_key?(owned.responses, "403")

      scoped = Auth.operation(op, [scopes: ["x"]], error: error).responses
      assert scoped["401"].description == "Unauthorized"
      assert scoped["403"] == %{description: "Kept"}
      assert Auth.operation(%{}, role: :admin).responses["403"] == %{description: "Forbidden"}
    end

    test "ImmAccess maps RequireAccess access names to scopes" do
      declaration = [access: [tag: "notes:read", group: :editors], owner: [account: :current]]
      assert ImmAccess.scopes(declaration) == ["tag:notes:read", "group:editors"]

      op = Auth.operation(%{}, declaration, scopes: ImmAccess)
      assert op.security == [%{"auth" => ["tag:notes:read", "group:editors"]}]
      assert op.description =~ "current account"
    end
  end

  describe "Typespec and Docs" do
    test "a view's @spec return becomes a schema" do
      {schema, components} = Typespec.return_schema(NoteJSON, :show, %{})
      assert is_map(schema)
      assert Jason.encode!({schema, components} |> Tuple.to_list()) =~ "title"
    end

    test "a custom Ecto type is typed as the type it stores" do
      assert ImmSpecNSwag.Fixtures.Tagged.__schema__(:type, :ref) == Ecto.UUID
      assert :ref in ImmSpecNSwag.Requests.filter_fields(ImmSpecNSwag.Fixtures.Tagged)
    end

    test "docs and short names" do
      assert Docs.short_name(NoteJSON) == "NoteJSON"
      assert Docs.moduledoc(NoteController) == "Notes."
      assert Docs.doc(NoteController, {:function, :show, 2}) == "Shows a note."
    end
  end

  describe "Responses" do
    test "finds render through put_view, and a typed json helper with its status" do
      assert [%{status: 200, body: {:render, NoteJSON, :show}}] =
               Responses.of(NoteController, :show)

      assert [%{status: 202, body: {:call, {ImmSpecNSwag.Fixtures.Bodies, :status}, _}}] =
               Responses.of(NoteController, :ping)
    end
  end

  describe "Headers" do
    test "adds response headers and request header params to every operation" do
      spec = %{
        paths: %{"/api/notes" => %{get: %{responses: %{"200" => %{description: "Success"}}}}}
      }

      %{paths: %{"/api/notes" => %{get: op}}} =
        Headers.apply(spec, response: ["cache-control"], request: [{"origin", %{type: "string"}}])

      assert op.responses["200"].headers["cache-control"] == %{schema: %{type: "string"}}
      assert [%{name: "origin", in: "header", required: false}] = op.parameters
    end

    test "takes a preset module" do
      spec = %{paths: %{"/x" => %{get: %{responses: %{"200" => %{}}}}}}

      %{paths: %{"/x" => %{get: op}}} =
        Headers.apply(spec, response: ImmSpecNSwag.ImmHeaders, request: ImmSpecNSwag.ImmHeaders)

      assert Map.has_key?(op.responses["200"].headers, "x-frame-options")
      assert [%{name: "origin"}] = op.parameters
    end

    test "leaves the spec alone without headers" do
      spec = %{paths: %{"/x" => %{get: %{}}}}
      assert Headers.apply(spec, []) == spec
    end
  end
end
