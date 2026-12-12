defmodule AmicCore.Rank.Nif.Edge do
  @moduledoc """
  An edge as the Rust NIF expects it.

  Mirrors the `NifEdge` struct in `native/amic_walk/src/lib.rs`; the field names
  and order must match. Kept as a separate module because Rustler matches structs
  by module name.
  """

  @enforce_keys [:from, :to, :weight]
  defstruct from: nil, to: nil, weight: 0.0

  @type t :: %__MODULE__{from: String.t(), to: String.t(), weight: float()}
end

defmodule AmicCore.Rank.Nif.Opts do
  @moduledoc """
  Rank options as the Rust NIF expects them.

  Mirrors the `NifOpts` struct in `native/amic_walk/src/lib.rs`; the field names
  and order must match.
  """

  defstruct limit: 200,
            restart: 0.15,
            iterations: 20,
            tolerance: 1.0e-6,
            exclude: [],
            prune_ratio: 1.0e-3

  @type t :: %__MODULE__{
          limit: non_neg_integer(),
          restart: float(),
          iterations: non_neg_integer(),
          tolerance: float(),
          exclude: [String.t()],
          prune_ratio: float()
        }
end
