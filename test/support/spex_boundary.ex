defmodule Rubedo.Spex do
  @moduledoc """
  The boundary every spex compiles into.

  A spex exercises the tool as a person does: keys and clicks go in through
  the window, and what Scenic was given to draw comes out. It would prove
  nothing if a scenario could set itself up, or make an assertion pass, by
  calling a pass or a process directly, so this boundary can reach only
  `Rubedo`'s exports (the public API and the semantic layer) and the test
  helpers.
  """

  use Boundary, deps: [Rubedo, Rubedo.TestHelpers], exports: []
end
