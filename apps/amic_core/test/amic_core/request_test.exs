defmodule AmicCore.RequestTest do
  use ExUnit.Case, async: true

  alias AmicCore.Request

  @alice "https://mastodon.example/users/alice"

  describe "new/1 validation" do
    test "requires a person of interest" do
      assert {:error, :missing_person_of_interest} = Request.new(%{})
    end

    test "rejects an empty person of interest" do
      assert {:error, :missing_person_of_interest} = Request.new(%{person_of_interest: ""})
    end

    test "rejects a non-binary person of interest" do
      assert {:error, :invalid_person_of_interest} = Request.new(%{person_of_interest: 42})
    end

    test "accepts a minimal request" do
      assert {:ok, req} = Request.new(%{person_of_interest: @alice})
      assert req.person_of_interest == @alice
      assert req.languages == []
      assert req.subjects == []
      assert req.exclude_blocked == true
      assert req.limit == 10
    end

    test "accepts keyword input" do
      assert {:ok, req} = Request.new(person_of_interest: @alice, languages: ["ca"])
      assert req.languages == ["ca"]
    end
  end

  describe "languages" do
    test "lowercases and deduplicates" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: ["CA", "ca", "EN"]})
      assert req.languages == ["ca", "en"]
    end

    test "drops invalid tags rather than failing" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: ["ca", "!!!", ""]})
      assert req.languages == ["ca"]
    end

    test "accepts region subtags" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: ["ca-ES", "en-GB"]})
      assert req.languages == ["ca-es", "en-gb"]
    end

    test "accepts three-letter primary subtags" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: ["ast"]})
      assert req.languages == ["ast"]
    end

    test "ignores non-list input" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: "ca"})
      assert req.languages == []
    end

    test "drops non-binary entries" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: ["ca", 42, nil]})
      assert req.languages == ["ca"]
    end
  end

  describe "subjects" do
    test "lowercases, trims and deduplicates" do
      {:ok, req} =
        Request.new(%{person_of_interest: @alice, subjects: ["Rust", " rust ", "Elixir"]})

      assert req.subjects == ["rust", "elixir"]
    end

    test "drops blank entries" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, subjects: ["", "  ", "rust"]})
      assert req.subjects == ["rust"]
    end

    test "keeps unknown subjects" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, subjects: ["quantum-basketweaving"]})
      assert req.subjects == ["quantum-basketweaving"]
    end

    test "ignores non-list input" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, subjects: "rust"})
      assert req.subjects == []
    end
  end

  describe "limit" do
    test "defaults to 10" do
      {:ok, req} = Request.new(%{person_of_interest: @alice})
      assert req.limit == 10
    end

    test "clamps to the maximum" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, limit: 5_000})
      assert req.limit == Request.max_limit()
    end

    test "rejects non-positive values by falling back to the default" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, limit: 0})
      assert req.limit == 10

      {:ok, req} = Request.new(%{person_of_interest: @alice, limit: -5})
      assert req.limit == 10
    end

    test "rejects non-integer values by falling back to the default" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, limit: "20"})
      assert req.limit == 10
    end
  end

  describe "exclude_blocked" do
    test "defaults to true" do
      {:ok, req} = Request.new(%{person_of_interest: @alice})
      assert req.exclude_blocked == true
    end

    test "can be disabled" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, exclude_blocked: false})
      assert req.exclude_blocked == false
    end
  end

  describe "to_map/1" do
    test "emits the FEP-7e9f shape" do
      {:ok, req} =
        Request.new(%{
          person_of_interest: @alice,
          languages: ["ca"],
          subjects: ["rust"],
          limit: 5
        })

      map = Request.to_map(req)

      assert map["type"] == "amic:SuggestionRequest"
      assert map["personOfInterest"] == @alice
      assert map["languages"] == ["ca"]
      assert map["subjects"] == ["rust"]
      assert map["limit"] == 5
    end

    test "omits empty optional fields" do
      {:ok, req} = Request.new(%{person_of_interest: @alice})
      map = Request.to_map(req)

      refute Map.has_key?(map, "languages")
      refute Map.has_key?(map, "subjects")
    end
  end

  describe "from_map/1" do
    test "parses a FEP-7e9f request" do
      map = %{
        "type" => "amic:SuggestionRequest",
        "personOfInterest" => @alice,
        "languages" => ["ca", "en"],
        "subjects" => ["rust"],
        "limit" => 5
      }

      assert {:ok, req} = Request.from_map(map)
      assert req.person_of_interest == @alice
      assert req.languages == ["ca", "en"]
      assert req.subjects == ["rust"]
      assert req.limit == 5
    end

    test "round-trips through to_map" do
      {:ok, req} = Request.new(%{person_of_interest: @alice, languages: ["ca"]})
      assert {:ok, parsed} = req |> Request.to_map() |> Request.from_map()
      assert parsed.person_of_interest == req.person_of_interest
      assert parsed.languages == req.languages
    end

    test "ignores unknown properties" do
      map = %{
        "type" => "amic:SuggestionRequest",
        "personOfInterest" => @alice,
        "somethingNew" => true
      }

      assert {:ok, _} = Request.from_map(map)
    end

    test "rejects an unexpected type" do
      assert {:error, {:unexpected_type, "Note"}} =
               Request.from_map(%{"type" => "Note"})
    end

    test "rejects a document with no type" do
      assert {:error, :missing_type} = Request.from_map(%{})
    end

    test "rejects a request with no person of interest" do
      assert {:error, :missing_person_of_interest} =
               Request.from_map(%{"type" => "amic:SuggestionRequest"})
    end
  end
end
