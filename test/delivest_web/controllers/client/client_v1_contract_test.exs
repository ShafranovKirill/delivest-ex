defmodule DelivestWeb.Client.V1ContractTest do
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/s3_v1_contract.json", __DIR__)
  # Added by 35d4b5c0 after the dfadbe5 snapshot; keep the historical fixture intact.
  @approved_response_enum_extensions %{"PromoReason.type" => ["first_order"]}
  @corrected_response_date_times [
    "ActiveOrder.cook_by",
    "ActiveOrder.inserted_at",
    "OrderResponse.data.cook_by"
  ]

  test "selected pre-S3 v1 routes and DTOs remain readable by old clients" do
    old = @fixture |> File.read!() |> Jason.decode!()
    current = DelivestWeb.OpenApi.spec() |> Jason.encode!() |> Jason.decode!()

    assert current["components"]["securitySchemes"]["bearer"] == %{
             "type" => "http",
             "scheme" => "bearer",
             "bearerFormat" => "JWT"
           }

    assert_contract!(old, current)
  end

  test "order modifiers expose the catalog identifier as an optional field on the v1 DTO" do
    current = DelivestWeb.OpenApi.spec() |> Jason.encode!() |> Jason.decode!()
    schemas = current["components"]["schemas"]

    assert get_in(schemas, ["OrderItemResponse", "properties", "modifiers", "items", "$ref"]) ==
             "#/components/schemas/ItemModifier"

    assert %{"type" => "string", "format" => "uuid", "nullable" => true} =
             get_in(schemas, ["ItemModifier", "properties", "modifier_id"])

    refute "modifier_id" in schemas["ItemModifier"]["required"]
  end

  test "order timestamps use RFC 3339 and checkout still accepts branch-local time" do
    spec = DelivestWeb.OpenApi.spec()
    schemas = spec.components.schemas
    request_time = schemas["CreateOrderRequest"].properties.cook_by

    assert %OpenApiSpex.Schema{anyOf: [%{format: :"date-time"}, _]} = request_time

    for value <- [nil, "2026-10-05T18:30", "2026-10-05T18:30:00", "2026-10-05T18:30:00+03:00"] do
      assert {:ok, _} = OpenApiSpex.cast_value(value, request_time, spec)
    end

    assert {:error, _} = OpenApiSpex.cast_value("not a date", request_time, spec)

    fields =
      ~w(cook_by inserted_at promised_delivery_at estimated_ready_at estimated_delivery_at)a

    for schema <- [schemas["ActiveOrder"], schemas["OrderResponse"].properties.data],
        field <- fields do
      timestamp = Map.fetch!(schema.properties, field)
      assert timestamp.format == :"date-time"
      assert {:ok, %DateTime{}} = OpenApiSpex.cast_value("2026-10-05T15:30:00Z", timestamp, spec)
      assert {:error, _} = OpenApiSpex.cast_value("2026-10-05T15:30:00", timestamp, spec)
    end
  end

  test "checkout validation errors require structured field details" do
    spec = DelivestWeb.OpenApi.spec()
    schema = spec.paths["/client/orders"].post.responses[422].content["application/json"].schema

    body = %{
      "error" => "validation_failed",
      "message" => "Validation failed",
      "details" => %{
        "customer_phone" => ["is invalid"],
        "address" => %{"apartment" => ["is too long"]},
        "items" => [%{}, %{"quantity" => ["is invalid"]}]
      }
    }

    assert {:ok, _} = OpenApiSpex.cast_value(body, schema, spec)
    assert {:error, _} = OpenApiSpex.cast_value(Map.delete(body, "details"), schema, spec)

    assert {:error, _} =
             OpenApiSpex.cast_value(
               put_in(body, ["details", "customer_phone"], "is invalid"),
               schema,
               spec
             )
  end

  test "the gate rejects removed fields, new request requirements, widened response values and nullable output" do
    old = @fixture |> File.read!() |> Jason.decode!()
    current = DelivestWeb.OpenApi.spec() |> Jason.encode!() |> Jason.decode!()

    removed =
      update_in(
        current,
        ["components", "schemas", "ActiveOrder", "properties"],
        &Map.delete(&1, "total_amount")
      )

    mandatory =
      update_in(
        current,
        ["components", "schemas", "CreateOrderRequest", "required"],
        &(&1 ++ ["cart_revision"])
      )

    widened =
      update_in(
        current,
        ["components", "schemas", "ActiveOrder", "properties", "status", "enum"],
        &(&1 ++ ["unknown_new_status"])
      )

    nullable =
      put_in(
        current,
        ["components", "schemas", "ActiveOrder", "properties", "total_amount", "nullable"],
        true
      )

    narrowed_request =
      update_in(
        current,
        ["components", "schemas", "CreateOrderRequest", "properties", "comment"],
        &Map.delete(&1, "nullable")
      )

    for candidate <- [removed, mandatory, widened, nullable, narrowed_request] do
      assert_raise ExUnit.AssertionError, fn -> assert_contract!(old, candidate) end
    end
  end

  defp assert_contract!(old, current) do
    for {path, methods} <- old["paths"], {method, statuses} <- methods do
      operation = get_in(current, ["paths", path, method])
      assert operation, "removed #{String.upcase(method)} #{path}"

      for status <- statuses do
        assert get_in(operation, ["responses", status]),
               "removed response #{status} for #{String.upcase(method)} #{path}"
      end
    end

    for {name, schema} <- old["schemas"] do
      current_schema = get_in(current, ["components", "schemas", name])
      assert current_schema, "removed DTO #{name}"

      assert_compatible(
        schema,
        current_schema,
        name,
        String.ends_with?(name, "Request")
      )
    end
  end

  defp assert_compatible(old, current, path, request?) do
    for key <- ~w(type $ref) do
      if Map.has_key?(old, key) do
        assert current[key] == old[key], "changed #{path}.#{key}"
      end
    end

    assert_compatible_format(old, current, path)

    if request? do
      assert old["nullable"] != true or current["nullable"] == true,
             "narrowed accepted nullable request #{path}"
    else
      assert current["nullable"] != true or old["nullable"] == true,
             "widened nullable response #{path}"
    end

    if Map.has_key?(old, "enum") do
      if request? do
        assert Enum.all?(old["enum"], &(&1 in (current["enum"] || []))),
               "removed accepted request enum at #{path}"
      else
        approved = Map.get(@approved_response_enum_extensions, path, [])
        assert current["enum"] == old["enum"] ++ approved, "changed response enum #{path}"
      end
    end

    required = current["required"] || []

    if request? do
      assert Enum.all?(required, &(&1 in (old["required"] || []))),
             "new required v1 request field at #{path}"
    else
      assert Enum.all?(old["required"] || [], &(&1 in required)),
             "removed required response field at #{path}"
    end

    if old["items"] do
      assert current["items"], "removed array items at #{path}"
      assert_compatible(old["items"], current["items"], "#{path}[]", request?)
    end

    for {field, old_field} <- old["properties"] || %{} do
      current_field = get_in(current, ["properties", field])
      assert current_field, "removed #{path}.#{field}"
      assert_compatible(old_field, current_field, "#{path}.#{field}", request?)
    end
  end

  defp assert_compatible_format(%{"format" => "date_time"}, current, "CreateOrderRequest.cook_by") do
    assert [
             %{"type" => "string", "format" => "date-time"},
             %{"type" => "string", "pattern" => local_time_pattern}
           ] = current["anyOf"]

    assert Regex.match?(Regex.compile!(local_time_pattern), "2026-10-05T18:30:00")
  end

  defp assert_compatible_format(%{"format" => "date_time"}, current, path)
       when path in @corrected_response_date_times do
    assert current["format"] == "date-time", "changed #{path}.format"
  end

  defp assert_compatible_format(%{"format" => format}, current, path) do
    assert current["format"] == format, "changed #{path}.format"
  end

  defp assert_compatible_format(_old, _current, _path), do: :ok
end
