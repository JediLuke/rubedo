defmodule Rubedo do
  @moduledoc """
  A graphical programming tool: programs are graphs of boxes joined by wires,
  and a box opens to show what is inside it.

  The pieces, from the inside out:

    * `Rubedo.Core` — graphs as data, and every pure pass over them: the file
      format, validation, elaboration of a hierarchy into a flat plan. No
      processes, no Scenic.
    * `Rubedo.Runtime` — a plan realised as processes: one host process per
      node, bounded wires between them, a supervisor per run. Also the
      workspace, which holds what the editor is showing.
    * `Rubedo.Kinds` — the node kinds that ship with the tool.
    * `Rubedo.GUI` — the window. It draws what is published and forwards
      input; it holds no editor state.

  Two modules are the public surface: `Rubedo.API` drives the tool and
  `Rubedo.Semantic` describes what is on screen. Black-box tests (spex)
  compile into a boundary that can reach only those two.
  """

  use Boundary, deps: [], exports: [API, Semantic]
end
