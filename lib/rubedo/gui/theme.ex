defmodule Rubedo.GUI.Theme do
  @moduledoc """
  The colours. Rubedo is the red stage of the alchemists' work, so the
  accent is red on a dark ground.
  """

  @colors %{
    bg: {24, 22, 26},
    grid: {34, 32, 37},
    bar: {34, 30, 36},
    bar_text: {214, 206, 212},
    crumb_here: {236, 108, 96},
    box: {46, 42, 50},
    box_title: {62, 56, 68},
    box_graph_title: {110, 44, 48},
    box_border: {92, 86, 100},
    box_selected: {236, 108, 96},
    box_problem: {214, 160, 60},
    text: {226, 220, 226},
    dim: {150, 142, 152},
    port: {170, 162, 176},
    port_fail: {214, 96, 96},
    wire: {128, 120, 136},
    wire_live: {236, 148, 96},
    value: {250, 214, 150},
    value_bg: {40, 34, 34},
    running: {120, 200, 130},
    stopped: {150, 142, 152},
    problem: {236, 150, 90}
  }

  @spec color(atom) :: {byte, byte, byte}
  def color(name), do: Map.fetch!(@colors, name)
end
