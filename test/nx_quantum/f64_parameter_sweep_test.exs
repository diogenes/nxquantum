defmodule NxQuantum.F64ParameterSweepTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.Gates

  test "deterministic f64 sweeps retain the input scalar precision and output order" do
    angles = [0.321_987_654_321_098_7, 1.123_456_789_012_345, 0.321_987_654_321_098_7]
    batch = Nx.tensor(angles, type: :f64)

    caller = self()

    builder = fn theta ->
      send(caller, {:built, Nx.to_number(theta)})
      assert Nx.type(theta) == {:f, 64}
      Gates.ry(Circuit.new(), 0, theta: theta)
    end

    assert {:ok, sequential} = Estimator.batched_expectation(builder, batch, precision: :f64)

    for angle <- angles do
      assert_receive {:built, actual}
      assert actual == angle
    end

    refute_received {:built, _}

    assert {:ok, parallel} =
             Estimator.batched_expectation(builder, batch, precision: :f64, parallel: true, max_concurrency: 2)

    for angle <- angles do
      assert_receive {:built, ^angle}
    end

    refute_received {:built, _}

    assert Nx.type(sequential) == {:f, 64}
    assert Nx.shape(sequential) == {3}
    assert Nx.to_flat_list(sequential) == Nx.to_flat_list(parallel)

    sequential
    |> Nx.to_flat_list()
    |> Enum.zip(angles)
    |> Enum.each(fn {actual, angle} -> assert_in_delta actual, :math.cos(angle), 1.0e-12 end)
  end

  test "nested precision retains precedence and default remains f32" do
    batch = Nx.tensor([0.321_987_654_321_098_7], type: :f64)
    assert {:ok, nested} = Estimator.batched_expectation(&build/1, batch, backend_opts: [precision: :f64])
    assert Nx.type(nested) == {:f, 64}
    assert_in_delta Nx.to_number(nested[0]), :math.cos(0.321_987_654_321_098_7), 1.0e-12

    assert {:ok, overridden} =
             Estimator.batched_expectation(&build/1, batch, precision: :f64, backend_opts: [precision: :f32])

    assert Nx.type(overridden) == {:f, 32}
    assert {:ok, default} = Estimator.batched_expectation(&build/1, batch)
    assert Nx.type(default) == {:f, 32}
  end

  defmodule PrecisionProbe do
    @moduledoc false
    def expectation(_circuit, _opts), do: Nx.tensor(0.25, type: :f32)
  end

  test "custom single-precision adapter results are not falsely widened" do
    batch = Nx.tensor([0.2, 0.4], type: :f64)
    assert {:ok, result} = Estimator.batched_expectation(&build/1, batch, precision: :f64, simulator: PrecisionProbe)
    assert Nx.type(result) == {:f, 32}
    assert Nx.to_flat_list(result) == [0.25, 0.25]
  end

  test "explicit f64 sweep does not force an f32 input to become f64" do
    params = Nx.tensor([0.25, 0.5], type: :f32)

    builder = fn theta ->
      assert Nx.type(theta) == {:f, 32}
      build(theta)
    end

    assert {:ok, result} = Estimator.batched_expectation(builder, params, precision: :f64)
    assert Nx.type(result) == {:f, 64}
  end

  test "f64 sweeps preserve invalid rank and empty input compatibility" do
    assert {:error, %{code: :invalid_batch_shape, received: {1, 1}}} =
             Estimator.batched_expectation(&build/1, Nx.tensor([[0.2]], type: :f64), precision: :f64)

    if Version.match?(to_string(Application.spec(:nx, :vsn)), "~> 1.0.0") do
      assert_raise RuntimeError, ~r/cannot build empty tensor/, fn -> Nx.tensor([], type: :f64) end
    else
      assert {:ok, empty} = Estimator.batched_expectation(&build/1, Nx.tensor([], type: :f64), precision: :f64)
      assert Nx.shape(empty) == {0}
      assert Nx.type(empty) == {:f, 64}
    end
  end

  defmodule MixedPrecisionProbe do
    @moduledoc false
    def expectation(%Circuit{operations: [op]}, _opts) do
      theta = Nx.to_number(op.params.theta)
      type = if theta < 0.3, do: :f32, else: :f64
      Nx.tensor(theta, type: type)
    end
  end

  test "mixed adapter result types are not claimed as wholly f64" do
    params = Nx.tensor([0.25, 0.5], type: :f64)

    assert {:ok, result} =
             Estimator.batched_expectation(&build/1, params, precision: :f64, simulator: MixedPrecisionProbe)

    assert Nx.type(result) == {:f, 32}
    assert Nx.to_flat_list(result) == [0.25, 0.5]
  end

  test "stochastic f64-requested sweeps retain the previous scalar f32 aggregate" do
    params = Nx.tensor([0.25, 0.5], type: :f64)

    builder = fn theta ->
      assert Nx.type(theta) == {:f, 32}
      build(theta)
    end

    assert {:ok, values} = Estimator.batched_expectation(builder, params, precision: :f64, noise: [depolarizing: 0.1])
    assert Nx.type(values) == {:f, 32}
  end

  test "f64 sweeps preserve the first typed error" do
    params = Nx.tensor([0.25, 0.5], type: :f64)

    invalid = fn theta ->
      %{build(theta) | measurement: %{observable: :pauli_z, wire: 4}}
    end

    assert {:error, %{code: :measurement_wire_out_of_range}} =
             Estimator.batched_expectation(invalid, params, precision: :f64)
  end

  defp build(theta), do: Gates.ry(Circuit.new(), 0, theta: theta)
end
