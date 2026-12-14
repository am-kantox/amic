defmodule AmicCliTest do
  use ExUnit.Case, async: true

  alias AmicCore.{Graph, Synthetic}

  @tmp System.tmp_dir!()

  defp write_fixture(name, opts \\ []) do
    path = Path.join(@tmp, name)

    Synthetic.build(Keyword.merge([actors: 25, seed: 11], opts))
    |> Synthetic.to_map()
    |> Jason.encode!(pretty: true)
    |> then(&File.write!(path, &1))

    path
  end

  describe "run/1 argument handling" do
    test "no arguments returns usage" do
      assert {:error, msg} = AmicCli.run([])
      assert String.contains?(msg, "Usage:")
    end

    test "help and --help return :ok" do
      assert :ok = AmicCli.run(["--help"])
      assert :ok = AmicCli.run(["-h"])
      assert :ok = AmicCli.run(["help"])
    end

    test "boolean flags do not swallow the following flag" do
      out = Path.join(@tmp, "amic_cli_communities.json")
      assert :ok = AmicCli.run(["generate", "--communities", "--out", out, "--actors", "12"])
      assert File.exists?(out)
    end

    test "unknown command returns an error" do
      assert {:error, msg} = AmicCli.run(["nope"])
      assert String.contains?(msg, "unknown command")
    end

    test "suggest without --graph returns an error" do
      assert {:error, msg} = AmicCli.run(["suggest", "--user", "actor1"])
      assert String.contains?(msg, "--graph")
    end

    test "suggest without --user returns an error" do
      assert {:error, msg} = AmicCli.run(["suggest", "--graph", "x.json"])
      assert String.contains?(msg, "--user")
    end

    test "suggest with a missing file returns an error" do
      assert {:error, msg} =
               AmicCli.run(["suggest", "--graph", "/nonexistent/x.json", "--user", "actor1"])

      assert String.contains?(msg, "could not load")
    end

    test "explain without --from returns an error" do
      assert {:error, msg} = AmicCli.run(["explain", "--graph", "x.json", "--to", "b"])
      assert String.contains?(msg, "--from")
    end

    test "crawl without --seed returns an error" do
      assert {:error, msg} = AmicCli.run(["crawl"])
      assert String.contains?(msg, "--seed")
    end

    test "db-suggest without --user returns an error" do
      assert {:error, msg} = AmicCli.run(["db-suggest"])
      assert String.contains?(msg, "--user")
    end
  end

  describe "suggest" do
    test "runs against a synthetic fixture" do
      path = write_fixture("amic_cli_suggest.json")
      assert :ok = AmicCli.run(["suggest", "--graph", path, "--user", "actor1"])
    end

    test "honours the limit flag" do
      path = write_fixture("amic_cli_limit.json")
      assert :ok = AmicCli.run(["suggest", "--graph", path, "--user", "actor1", "--limit", "3"])
    end

    test "accepts a language filter" do
      path = write_fixture("amic_cli_langs.json")
      assert :ok = AmicCli.run(["suggest", "--graph", path, "--user", "actor1", "--langs", "en"])
    end

    test "an unknown user surfaces the engine error" do
      path = write_fixture("amic_cli_unknown.json")
      assert {:error, msg} = AmicCli.run(["suggest", "--graph", path, "--user", "ghost"])
      assert String.contains?(msg, "unknown_seed")
    end
  end

  describe "explain" do
    test "reports an existing edge" do
      path = write_fixture("amic_cli_explain.json")
      graph = path |> File.read!() |> Jason.decode!() |> Synthetic.from_map()
      [{from, to} | _] = Map.keys(graph.edges)
      assert :ok = AmicCli.run(["explain", "--graph", path, "--from", from, "--to", to])
    end

    test "reports a missing edge without failing" do
      path = write_fixture("amic_cli_noedge.json")
      assert :ok = AmicCli.run(["explain", "--graph", path, "--from", "a", "--to", "b"])
    end
  end

  describe "generate" do
    test "writes a loadable fixture" do
      out = Path.join(@tmp, "amic_cli_generated.json")
      assert :ok = AmicCli.run(["generate", "--out", out, "--actors", "10", "--seed", "3"])

      graph = out |> File.read!() |> Jason.decode!() |> Synthetic.from_map()
      assert Graph.size(graph) == 10
    end
  end
end
