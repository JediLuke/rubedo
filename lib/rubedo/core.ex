defmodule Rubedo.Core do
  @moduledoc """
  Graphs as data, with nothing attached.

  Everything in here is a pure function of its arguments. There is no
  process, no file, no clock and no Scenic. The boundary is strict, so a
  reference from this namespace to any other application fails the build;
  that is what keeps every pass over a graph testable in milliseconds.

  The passes, in the order a graph goes through them:

    * `Rubedo.Core.Format` reads a definition from plain data and writes it
      back; `Rubedo.Core.Canonical` turns that data into text that is the
      same every time.
    * `Rubedo.Core.Elaborate` flattens a hierarchy of definitions into a
      `Rubedo.Core.Plan`: every box that is not itself a graph, named by the
      path that leads to it, and the wires that join them.
    * `Rubedo.Core.Validate` checks a plan before anything runs.
  """

  use Boundary,
    type: :strict,
    deps: [],
    exports: [
      Canonical,
      Diagnostic,
      Edit,
      Editor,
      Edge,
      Elaborate,
      Envelope,
      Format,
      Fuse,
      Graph,
      Kind,
      Layout,
      Library,
      Node,
      Plan,
      Trace,
      Type,
      Validate,
      View
    ]
end
