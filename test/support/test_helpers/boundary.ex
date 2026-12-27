defmodule Rubedo.TestHelpers do
  @moduledoc """
  Helpers the spex may use: a driver that clicks and types into the real
  window and reads back what the tool says is on screen. They go through
  Scenic and the public API only.
  """

  use Boundary, deps: [Rubedo], exports: [Window]
end
