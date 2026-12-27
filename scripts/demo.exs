# A tour of Rubedo, played in its own window with a real pointer and real
# keys (xdotool), so what it shows is what a person at the keyboard gets.
#
#   mix run scripts/demo.exs
#
# It checks as it goes: each step waits for the window to show what the step
# was for, and the tour stops with an error when it does not. With
# RUBEDO_DEMO_RECORD=/path/to/file.mkv the screen is recorded as it plays
# (ffmpeg, X11 only); scripts/make_readme_gif turns that into the README gif.

defmodule Tour do
  alias Rubedo.Semantic

  @size {1280, 800}

  # ── the pointer and the keys ────────────────────────────────────────────

  def xdo(args), do: {_, 0} = System.cmd("xdotool", Enum.map(args, &to_string/1))

  def focus do
    # the window is on the screen a moment after the workspace has it
    await("the window is not on the screen", fn ->
      match?({_, 0}, System.cmd("xdotool", ["search", "--name", "^Rubedo$"]))
    end)

    {out, 0} = System.cmd("xdotool", ["search", "--name", "^Rubedo$"])
    [window | _] = String.split(out)
    xdo(["windowfocus", window])
    Process.put(:pointer, {640, 500})
    xdo(["mousemove", 640, 500])
  end

  @doc "Move the pointer there the way a hand does: quickly, then slowing."
  def glide({tx, ty}) do
    {fx, fy} = Process.get(:pointer)
    steps = max(8, round(:math.sqrt((tx - fx) ** 2 + (ty - fy) ** 2) / 14))

    for i <- 1..steps do
      t = 1 - :math.pow(1 - i / steps, 3)
      xdo(["mousemove", round(fx + (tx - fx) * t), round(fy + (ty - fy) * t)])
      Process.sleep(12)
    end

    Process.put(:pointer, {tx, ty})
    pause(150)
  end

  def click(point) do
    glide(point)
    xdo(["click", 1])
    pause(250)
  end

  def double_click(point) do
    glide(point)
    xdo(["click", "--repeat", 2, "--delay", 90, 1])
    pause(250)
  end

  def drag(from, to) do
    glide(from)
    xdo(["mousedown", 1])
    pause(120)
    glide(to)
    xdo(["mouseup", 1])
    pause(250)
  end

  def key(name) do
    xdo(["key", name])
    pause(200)
  end

  def pause(ms), do: Process.sleep(ms)

  # ── what is in the window ───────────────────────────────────────────────

  def boxes, do: for(%{id: {:box, id}} <- Semantic.nodes(), do: id)

  def title(id) do
    %{bounds: %{x: x, y: y, w: w}} = Semantic.node({:box, id})
    {x + w / 2, y + 12}
  end

  def port(id, side, name) do
    %{ports: %{^side => %{^name => point}}} = Semantic.node({:box, id})
    point
  end

  def running?, do: Semantic.node(:status).running
  def stepping?, do: Semantic.node(:status).debug

  def path do
    %{label: label} = Semantic.node(:path)
    label
  end

  @doc "Wait until the window shows it. The tour stops here when it never does."
  def await(what, condition, left \\ 100) do
    cond do
      condition.() -> :ok
      left == 0 -> raise "the tour stopped: #{what}"
      true -> pause(50) && await(what, condition, left - 1)
    end
  end

  @doc "Open the palette and pick a kind from it. Returns the new box's name."
  def add(kind) do
    before = boxes()
    key("a")
    await("the palette did not open", fn -> Semantic.node({:palette, kind}) != nil end)
    pause(500)
    %{bounds: %{x: x, y: y, w: w, h: h}} = Semantic.node({:palette, kind})
    click({x + w / 2, y + h / 2})
    await("no #{kind} box was added", fn -> length(boxes()) == length(before) + 1 end)
    [name] = boxes() -- before
    name
  end

  # ── recording ───────────────────────────────────────────────────────────

  def record(nil), do: nil

  def record(file) do
    {w, h} = @size

    Port.open({:spawn_executable, System.find_executable("ffmpeg")}, [
      :binary,
      :exit_status,
      args:
        ~w(-loglevel error -y -f x11grab -framerate 20 -video_size #{w}x#{h}) ++
          ["-i", System.fetch_env!("DISPLAY"), "-c:v", "libx264", "-qp", "0"] ++
          ["-preset", "ultrafast", file]
    ])
  end

  def finish(nil), do: :ok

  def finish(port) do
    Port.command(port, "q")

    receive do
      {^port, {:exit_status, 0}} -> :ok
    after
      10_000 -> raise "the recording did not finish"
    end
  end

  # ── the tour ────────────────────────────────────────────────────────────

  def play do
    await("the window did not open", fn -> Semantic.node({:box, "tick"}) != nil end)
    pause(1_500)
    focus()
    recording = record(System.get_env("RUBEDO_DEMO_RECORD"))
    pause(1_200)

    # 1. run it: every box is a process, and the wires show what last went down them
    key("space")
    await("the graph did not run", fn -> running?() end)
    pause(2_800)

    # 2. a box that is a graph opens, while it runs
    double_click(title("scale"))
    await("scale did not open", fn -> path() =~ "scale" end)
    pause(2_600)
    key("Escape")
    await("did not come back out", fn -> not (path() =~ "scale") end)
    pause(600)

    # 3. change the program without stopping it: a fuzzy controller on the end
    fuzzy = add("fuzzy")
    drag(title(fuzzy), {560, 430})
    gauge = add("collect")
    drag(title(gauge), {830, 430})
    drag(port("scale", :out, "y"), port(fuzzy, :in, "temp"))
    drag(port(fuzzy, :out, "fan"), port(gauge, :in, "in"))
    await("the run did not carry on", fn -> running?() end)
    pause(2_600)

    # 4. a box of another kind opens into that kind's own editor
    double_click(title(fuzzy))
    await("the fuzzy editor did not open", fn -> Semantic.node(:page) != nil end)
    pause(3_000)
    key("Escape")
    pause(600)

    # 5. and a box of code opens onto its source
    code = add("elixir")
    drag(title(code), {200, 300})
    drag(port("tick", :out, "out"), port(code, :in, "in"))
    pause(1_200)
    double_click(title(code))
    await("the source did not open", fn -> Semantic.node(:code) != nil end)
    pause(3_000)
    key("Escape")
    pause(600)

    # 6. stop, then walk it one message at a time
    key("space")
    await("the run did not stop", fn -> not running?() end)
    pause(500)
    key("d")
    await("step mode did not start", fn -> stepping?() end)

    for _ <- 1..10 do
      key("n")
      pause(260)
    end

    pause(1_200)
    key("d")
    pause(800)

    finish(recording)
  end
end

Tour.play()
System.halt(0)
