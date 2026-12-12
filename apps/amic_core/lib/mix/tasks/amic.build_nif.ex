defmodule Mix.Tasks.Amic.BuildNif do
  @shortdoc "Builds the Rust walk NIF and copies it into priv/"

  @moduledoc """
  Builds the Rust walk NIF and copies it into `apps/amic_core/priv/native/`.

      mix amic.build_nif

  ## Why a task

  The NIF is optional: Amic runs on the pure-Elixir walk without it. But when it
  *is* wanted, the build has two failure modes that cost an hour to diagnose if
  done by hand:

    1. the `.so` must be copied into `priv/native/` **before** the module is
       compiled, or `@on_load` fails and the module caches that failure;
    2. a stale beam in `_build` keeps reporting the NIF as unavailable even
       after the `.so` appears.

  This task does both steps in the right order and recompiles afterwards, so
  `AmicCore.Rank.Nif.available?/0` is true as soon as it finishes.

  ## Requirements

  A Rust toolchain (`cargo`). If it is missing the task fails with a clear
  message rather than a stack trace.
  """

  use Mix.Task

  @crate_dir "native/amic_walk"
  @core_dir "native/amic_walk_core"
  @priv_dir "apps/amic_core/priv/native"
  @lib_name "amic_walk"

  @impl Mix.Task
  def run(_args) do
    unless System.find_executable("cargo") do
      Mix.raise("""
      cargo not found. Install a Rust toolchain to build the walk NIF:

          https://rustup.rs

      Amic works without it: the pure-Elixir engine is used automatically.
      """)
    end

    test_core()
    build()
    copy()
    recompile()
    verify()
  end

  # The algorithm crate is a plain rlib with no NIF dependency, so its tests can
  # link and run standalone. The NIF crate cannot be tested that way: Rustler
  # resolves enif_* symbols from the BEAM at load time.
  defp test_core do
    Mix.shell().info("Testing #{@core_dir}...")

    {output, status} = System.cmd("cargo", ["test"], cd: @core_dir, stderr_to_stdout: true)

    if status != 0 do
      Mix.raise("cargo test failed:\n#{output}")
    end
  end

  defp build do
    Mix.shell().info("Building #{@lib_name}...")

    {output, status} =
      System.cmd("cargo", ["build", "--release"], cd: @crate_dir, stderr_to_stdout: true)

    if status != 0 do
      Mix.raise("cargo build failed:\n#{output}")
    end
  end

  defp copy do
    File.mkdir_p!(@priv_dir)

    source = Path.join([@crate_dir, "target", "release", lib_file()])
    destination = Path.join(@priv_dir, lib_file())

    unless File.exists?(source) do
      Mix.raise("expected #{source} to exist after a successful cargo build")
    end

    File.cp!(source, destination)
    Mix.shell().info("Copied #{destination}")
  end

  # The module's @on_load runs at compile time, so a stale beam keeps reporting
  # the NIF as unavailable even once the library is in place.
  defp recompile do
    Mix.Task.reenable("compile")
    Mix.Task.run("compile", ["--force"])
  end

  defp verify do
    case Code.ensure_loaded(AmicCore.Rank.Nif) do
      {:module, _} ->
        if AmicCore.Rank.Nif.available?() do
          Mix.shell().info("Rust walk NIF loaded.")
        else
          Mix.raise("""
          The library was built and copied, but the NIF did not load.

          Check that #{Path.join(@priv_dir, lib_file())} matches this OTP/arch.
          """)
        end

      {:error, reason} ->
        Mix.raise("could not load AmicCore.Rank.Nif: #{inspect(reason)}")
    end
  end

  # Platform-specific shared library name.
  defp lib_file do
    case :os.type() do
      {:win32, _} -> "#{@lib_name}.dll"
      {:unix, :darwin} -> "lib#{@lib_name}.dylib"
      _ -> "lib#{@lib_name}.so"
    end
  end
end
