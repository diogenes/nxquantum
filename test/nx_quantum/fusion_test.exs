defmodule NxQuantum.FusionTest do
  use ExUnit.Case, async: false

  import Bitwise
  import Nx.Defn

  alias Nx.Defn.Evaluator
  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Adapters.Simulators.StateVector.Fusion
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation
  alias NxQuantum.TestSupport.DenseReference
  alias NxQuantum.TestSupport.FusionFixtures, as: Fixtures
  alias NxQuantum.TestSupport.RandomCircuits

  defn execute(state, inputs, opts \\ []) do
    opts = keyword!(opts, plan: [])
    Fusion.apply_plan(state, opts[:plan], inputs)
  end

  defp op(name, wires, params \\ []), do: GateOperation.new(name, wires, params)

  defp circuit(qubits, operations) do
    Enum.reduce(operations, Circuit.new(qubits: qubits), &Circuit.add_gate(&2, &1))
  end

  defp expected(qubits, operations) when qubits <= 6 do
    size = 1 <<< qubits

    # DenseReference's wire 0 is MSB; reverse basis-index bits to compare
    # against the state-vector adapter's little-endian order.
    indices =
      for i <- 0..(size - 1) do
        Enum.reduce(0..(qubits - 1), 0, fn bit, acc ->
          acc ||| (i >>> bit &&& 1) <<< (qubits - 1 - bit)
        end)
      end

    qubits
    |> DenseReference.unitary(operations)
    |> Nx.slice([0, 0], [size, 1])
    |> Nx.reshape({size})
    |> Nx.take(Nx.tensor(indices, type: :s64))
  end

  # Above the independent full dense test oracle's width, use the separate
  # independently implemented gate-wise complex128 state-vector reference.
  defp expected(qubits, operations), do: qubits |> circuit(operations) |> Float64Path.evolve()

  defp max_delta(actual, expected) do
    actual
    |> Nx.subtract(expected)
    |> Nx.abs()
    |> Nx.reduce_max()
    |> Nx.to_number()
  end

  defp check(operations, qubits, type, tolerance, compiler \\ Evaluator) do
    state = Fixtures.initial(qubits, type)
    inputs = Fixtures.inputs(operations, type)
    fused = Fusion.plan(operations, qubits)
    unfused = Fusion.unfused_plan(operations, qubits)

    jit = fn plan ->
      opts = if compiler == EXLA, do: [compiler: compiler, client: :host], else: [compiler: compiler]

      (&execute/3)
      |> Nx.Defn.compile(
        [Nx.to_template(state), Nx.to_template(inputs), [plan: plan]],
        opts
      )
      |> then(& &1.(state, inputs))
      |> Nx.backend_transfer(Nx.BinaryBackend)
    end

    actual = jit.(fused)
    direct = jit.(unfused)
    oracle = expected(qubits, operations)
    assert Nx.type(actual) == type
    assert Nx.shape(actual) == {1 <<< qubits}
    assert max_delta(actual, oracle) <= tolerance
    assert max_delta(direct, oracle) <= tolerance
    assert max_delta(actual, direct) <= tolerance
    assert_in_delta Nx.to_number(Nx.sum(Nx.pow(Nx.abs(actual), 2))), 1.0, tolerance
  end

  test "greedy planner separates diagonal runs and caps nonadjacent wire union" do
    ops = [
      op(:h, [4]),
      op(:rx, [0], theta: 0.2),
      op(:cnot, [4, 2]),
      op(:y, [1]),
      op(:ry, [3], theta: -0.6),
      op(:z, [4]),
      op(:rz, [0], theta: 0.8),
      op(:h, [4]),
      op(:rz, [0], theta: -0.1)
    ]

    plan = Fusion.plan(ops, 5)

    assert Enum.map(plan, &{&1.kind, &1.wires}) == [
             {:dense, [0, 1, 2, 4]},
             {:dense, [3]},
             {:diagonal, [0, 4]},
             {:dense, [4]},
             {:diagonal, [0]}
           ]

    assert Enum.map(plan, &length(&1.steps)) == [4, 1, 2, 1, 1]
    assert Enum.all?(Fusion.plan(ops, 5, 2), &(length(&1.wires) <= 2))
    assert length(Fusion.unfused_plan(ops, 5)) == length(ops)
  end

  test "topology ignores gate values but distinguishes local CNOT direction" do
    a = [op(:h, [2]), op(:ry, [0], theta: 0.3), op(:cnot, [2, 0])]
    b = [op(:h, [2]), op(:ry, [0], theta: Nx.tensor(1.2345678901234, type: :f64)), op(:cnot, [2, 0])]
    reversed = [op(:h, [2]), op(:ry, [0], theta: 0.3), op(:cnot, [0, 2])]

    assert Fusion.plan(a, 3) == Fusion.plan(b, 3)
    refute Fusion.plan(a, 3) == Fusion.plan(reversed, 3)
  end

  test "invalid planning inputs do not silently construct unsupported blocks" do
    assert_raise ArgumentError, fn -> Fusion.plan([op(:cnot, [0, 1])], 2, 1) end
    assert_raise ArgumentError, fn -> Fusion.plan([op(:h, [0])], 1, 5) end
    assert_raise ArgumentError, fn -> Fusion.plan([op(:swap, [0, 1])], 2) end
    assert_raise ArgumentError, fn -> Fusion.plan([op(:h, [2])], 2) end
    assert_raise ArgumentError, fn -> Fusion.plan([op(:cnot, [1, 1])], 2) end
    assert_raise ArgumentError, fn -> Fusion.plan([], 0) end
  end

  test "empty and singleton plans apply correctly" do
    assert Fusion.plan([], 1) == []
    initial = Fixtures.initial(1, {:c, 128})
    assert Fusion.apply_plan(initial, [], {}) == initial
    check([op(:h, [0])], 1, {:c, 128}, 1.0e-12)
    check([op(:z, [0])], 1, {:c, 64}, 1.0e-6)
    check([op(:x, [1]), op(:cnot, [1, 0])], 2, {:c, 128}, 1.0e-12)
  end

  test "phase-sensitive noncommuting order and asymmetric CNOT agree with dense reference" do
    ops = [
      op(:h, [3]),
      op(:x, [0]),
      op(:y, [2]),
      op(:cnot, [3, 0]),
      op(:cnot, [0, 2]),
      op(:rz, [0], theta: 0.87),
      op(:z, [3]),
      op(:rz, [0], theta: -0.12),
      op(:h, [0]),
      op(:rz, [0], theta: 0.4),
      op(:h, [0]),
      op(:rx, [1], theta: -0.73),
      op(:ry, [2], theta: 1.18)
    ]

    check(ops, 4, {:c, 64}, 1.0e-6)
    check(ops, 4, {:c, 128}, 1.0e-12)

    theta = 0.7123456789
    phase_ops = [op(:h, [0]), op(:rz, [0], theta: theta)]

    result =
      Fusion.apply_plan(Fixtures.initial(1, {:c, 128}), Fusion.plan(phase_ops, 1), Fixtures.inputs(phase_ops, {:c, 128}))

    [a, b] = Nx.to_flat_list(result)
    exp_y = Complex.multiply(Complex.conjugate(a), b).im * 2.0
    assert_in_delta exp_y, :math.sin(theta), 1.0e-12
  end

  test "three fixed seeds and all widths through ten agree with independent reference at both precisions" do
    for seed <- [11, 29, 71], qubits <- 1..10 do
      {ops, _} = RandomCircuits.operations(RandomCircuits.seeded({seed, qubits, 23}), qubits, 12)
      check(ops, qubits, {:c, 64}, 1.0e-6)
      check(ops, qubits, {:c, 128}, 1.0e-12)
    end
  end

  test "one compiled function reuses dynamic coefficients without stale parameters" do
    for type <- [{:c, 64}, {:c, 128}] do
      base = [
        op(:h, [2]),
        op(:rx, [0], theta: 0.2),
        op(:cnot, [2, 0]),
        op(:ry, [2], theta: 0.3),
        op(:z, [1]),
        op(:rz, [2], theta: 0.1)
      ]

      state = Fixtures.initial(3, type)
      plan = Fusion.plan(base, 3)
      template = Fixtures.inputs(base, type)

      fun =
        Nx.Defn.compile(&execute/3, [Nx.to_template(state), Nx.to_template(template), [plan: plan]], compiler: Evaluator)

      for theta <- [0.1, -0.9, 1.2345678901234] do
        ops = List.replace_at(base, 1, op(:rx, [0], theta: Nx.tensor(theta, type: :f64)))
        assert Fusion.plan(ops, 3) == plan
        tolerance = if type == {:c, 64}, do: 1.0e-6, else: 1.0e-12
        assert max_delta(fun.(state, Fixtures.inputs(ops, type)), expected(3, ops)) <= tolerance
      end
    end
  end

  test "bounded local matrix supports wide state without embedding full-system gate" do
    ops = [op(:h, [13]), op(:cnot, [13, 0]), op(:h, [0]), op(:h, [0])]
    state = Fixtures.initial(14, {:c, 128})
    plan = Fusion.plan(ops, 14)
    assert Enum.map(plan, &length(&1.wires)) == [2]
    actual = Fusion.apply_plan(state, plan, Fixtures.inputs(ops, {:c, 128}))
    assert_in_delta Nx.to_number(Nx.sum(Nx.pow(Nx.abs(actual), 2))), 1.0, 1.0e-12
    assert_in_delta Nx.to_number(Nx.abs(actual[0])), 1.0 / :math.sqrt(2.0), 1.0e-12
    assert_in_delta Nx.to_number(Nx.abs(actual[8193])), 1.0 / :math.sqrt(2.0), 1.0e-12
  end

  if Code.ensure_loaded?(EXLA) do
    setup do
      assert {:ok, _} = Application.ensure_all_started(:exla)
      :ok
    end

    test "native EXLA reuses one fused executable for changed dynamic c64/c128 inputs" do
      for type <- [{:c, 64}, {:c, 128}] do
        ops = [
          op(:h, [3]),
          op(:rx, [0], theta: 0.2),
          op(:cnot, [3, 0]),
          op(:ry, [3], theta: 0.5),
          op(:z, [0]),
          op(:rz, [3], theta: -0.2)
        ]

        state = Fixtures.initial(4, type)
        plan = Fusion.plan(ops, 4)
        inputs = Fixtures.inputs(ops, type)

        fun =
          Nx.Defn.compile(&execute/3, [Nx.to_template(state), Nx.to_template(inputs), [plan: plan]],
            compiler: EXLA,
            client: :host,
            cache: false
          )

        for theta <- [0.1, -1.2, 0.71345678901234] do
          changed = List.replace_at(ops, 1, op(:rx, [0], theta: Nx.tensor(theta, type: :f64)))
          actual = fun.(state, Fixtures.inputs(changed, type))
          assert match?(%{__struct__: EXLA.Backend}, actual.data)
          tolerance = if type == {:c, 64}, do: 1.0e-6, else: 1.0e-12
          assert max_delta(Nx.backend_transfer(actual, Nx.BinaryBackend), expected(4, changed)) <= tolerance
        end
      end
    end

    test "direct CNOT uses backend indices rather than a host full-width permutation input" do
      plan = Fusion.unfused_plan([op(:cnot, [9, 0])], 10)
      state = Fixtures.initial(10, {:c, 64})
      %{mlir_module: ir} = EXLA.to_mlir_module(&execute/3, [state, {{}}, [plan: plan]], client: :host, cache: false)
      assert ir =~ "stablehlo.iota"
      assert ir =~ "stablehlo.gather"
      refute ir =~ "tensor<1024xi64> {mhlo.layout_mode"
    end

    test "native EXLA evaluates fused and unfused f32 and f64 circuits" do
      for seed <- [11, 29, 71], qubits <- [1, 4, 10] do
        {ops, _} = RandomCircuits.operations(RandomCircuits.seeded({seed, qubits, 31}), qubits, 8)
        check(ops, qubits, {:c, 64}, 1.0e-6, EXLA)
        check(ops, qubits, {:c, 128}, 1.0e-12, EXLA)
      end
    end
  end
end
