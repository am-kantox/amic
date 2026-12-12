defmodule AmicNlp.LanguageTest do
  use ExUnit.Case, async: true

  alias AmicNlp.Language

  describe "detect/2" do
    test "recognises English" do
      assert {:ok, "en", conf} =
               Language.detect("The cat is on the mat and it was not happy with that")

      assert conf > 0.5
    end

    test "recognises Catalan" do
      assert {:ok, "ca", conf} =
               Language.detect("El gat és a la taula i no està content amb això")

      assert conf > 0.4
    end

    test "recognises Spanish" do
      assert {:ok, "es", conf} =
               Language.detect("El gato está en la mesa y no está contento con eso")

      assert conf > 0.3
    end

    test "recognises German" do
      assert {:ok, "de", conf} =
               Language.detect("Die Katze ist nicht auf dem Tisch und das ist gut")

      assert conf > 0.5
    end

    test "recognises French" do
      assert {:ok, "fr", conf} =
               Language.detect("Le chat est sur la table et il ne veut pas de ceci")

      assert conf > 0.4
    end

    test "recognises Italian" do
      assert {:ok, "it", conf} =
               Language.detect("Il gatto è sulla tavola e non è contento di questo")

      assert conf > 0.3
    end

    test "recognises Portuguese" do
      assert {:ok, "pt", conf} =
               Language.detect("O gato está na mesa e não está contente com isso")

      assert conf > 0.3
    end

    test "returns undetermined for text with no stopwords" do
      assert {:error, :undetermined} = Language.detect("zxcv qwer asdf")
    end

    test "returns empty for empty input" do
      assert {:error, :empty} = Language.detect("")
      assert {:error, :empty} = Language.detect(nil)
    end

    test "respects the language restriction" do
      text = "El gat és a la taula i no està content"

      assert {:ok, "ca", _} = Language.detect(text, languages: ["ca", "en"])
    end

    test "returns undetermined when the restriction excludes the true language" do
      text = "The cat is on the mat and it was not happy"
      assert {:error, :undetermined} = Language.detect(text, languages: ["ca"])
    end

    test "respects a high threshold" do
      # "the cat" has one stopword out of one recognised, so confidence is 1.0.
      # A threshold above 1.0 can never be met.
      assert {:error, :undetermined} =
               Language.detect("the cat", threshold: 1.01)
    end

    test "confidence is the winning language's share of recognised stopwords" do
      assert {:ok, "en", conf} = Language.detect("the the the cat")
      assert_in_delta conf, 1.0, 0.001
    end
  end

  describe "tokenize/1" do
    test "lowercases" do
      assert Language.tokenize("Hello World") == ["hello", "world"]
    end

    test "strips URLs" do
      assert Language.tokenize("check https://example.com/foo now") == ["check", "now"]
    end

    test "strips mentions" do
      assert Language.tokenize("hey @alice look") == ["hey", "look"]
    end

    test "strips hashtag sigils but keeps the word" do
      assert Language.tokenize("#rust is fun") == ["rust", "is", "fun"]
    end

    test "keeps unicode letters" do
      assert "és" in Language.tokenize("El gat és aquí")
    end

    test "handles empty input" do
      assert Language.tokenize("") == []
    end
  end

  describe "languages/0 and stopwords/1" do
    test "lists the supported languages" do
      langs = Language.languages()
      assert "ca" in langs
      assert "en" in langs
      assert "es" in langs
    end

    test "returns stopwords for a known language" do
      assert "the" in Language.stopwords("en")
    end

    test "returns an empty list for an unknown language" do
      assert Language.stopwords("xx") == []
    end
  end
end
