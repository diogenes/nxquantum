# Reproduce with /usr/bin/time -v env MIX_ENV=test NXQ_ENABLE_EXLA=0 \
#   NXQ_ENABLE_TORCHX=0 ERL_FLAGS='+S 4:4' mix run bench/adjoint_two_state.exs -- 6 4 3 f32 real
# Run each width/depth in a fresh VM for process RSS. Use "constant" objective to isolate
# the adjoint work (the returned objective value is a dummy in this mode).
alias NxQuantum.Circuit
alias NxQuantum.Gates
alias NxQuantum.Grad

args = Enum.reject(System.argv(), &(&1 == "--"))

{width, layers, iterations, precision, objective_mode} =
  case args do
    [width, layers, iterations, precision, objective_mode]
    when precision in ["f32", "f64"] and objective_mode in ["real", "constant"] ->
      {String.to_integer(width), String.to_integer(layers), String.to_integer(iterations),
       String.to_existing_atom(precision), objective_mode}

    [] ->
      {6, 4, 3, :f32, "real"}

    _ ->
      raise("usage: bench/adjoint_two_state.exs [width layers iterations f32|f64 real|constant]")
  end

if width < 2 or layers < 1 or iterations < 1, do: raise("invalid benchmark dimensions")

param_count = width * layers

params =
  0..(param_count - 1)
  |> Enum.map(fn i -> 0.13 + :math.sin(i * 0.37) end)
  |> Nx.tensor(type: precision)

builder = fn p ->
  Enum.reduce(0..(layers - 1), Circuit.new(qubits: width), fn layer, c ->
    c =
      Enum.reduce(0..(width - 1), c, fn wire, acc ->
        theta = p[layer * width + wire]

        case rem(wire + layer, 3) do
          0 -> Gates.rx(acc, wire, theta: theta)
          1 -> Gates.ry(acc, wire, theta: theta)
          2 -> Gates.rz(acc, wire, theta: theta)
        end
      end)

    Enum.reduce(0..(width - 2), c, fn wire, acc ->
      Gates.cnot(acc, control: wire, target: wire + 1)
    end)
  end)
end

objective =
  case objective_mode do
    "real" -> fn p -> Circuit.expectation(builder.(p), observable: :pauli_y, wire: width - 1, precision: precision) end
    "constant" -> fn _p -> Nx.tensor(0.0, type: precision) end
  end

adjoint_builder = fn p ->
  p |> builder.() |> Map.put(:measurement, %{observable: :pauli_y, wire: width - 1})
end

call = fn ->
  Grad.value_and_grad(objective, params, mode: :adjoint, circuit_builder: adjoint_builder, precision: precision)
end

# Warm up once, and force host scalar reads of every result before stopping timer.
_ = call.()

samples =
  for _ <- 1..iterations do
    {us, {value, grad}} =
      :timer.tc(fn ->
        {v, g} = call.()
        {Nx.to_number(v), Nx.to_number(Nx.sum(Nx.abs(g)))}
      end)

    %{elapsed_us: us, value: value, gradient_l1: grad}
  end

IO.inspect(
  %{
    width: width,
    layers: layers,
    gates: layers * (2 * width - 1),
    parameters: param_count,
    precision: precision,
    objective: objective_mode,
    warmup: 1,
    samples: samples
  }, label: "adjoint_benchmark", limit: :infinity)
