defmodule NxQuantum.GradTwoStateTest do
  use ExUnit.Case, async: true

  alias NxQuantum.Circuit
  alias NxQuantum.Gates
  alias NxQuantum.Grad
  alias NxQuantum.Grad.Error

  @f64_tol 1.0e-12
  @shift_tol 1.0e-10

  defp gradient(builder, params, observable, wire, precision) do
    objective = fn p ->
      p |> builder.() |> Circuit.expectation(observable: observable, wire: wire, precision: precision)
    end

    adjoint_builder = fn p ->
      p |> builder.() |> Map.put(:measurement, %{observable: observable, wire: wire})
    end

    {value, grad} =
      Grad.value_and_grad(objective, params,
        mode: :adjoint,
        precision: precision,
        circuit_builder: adjoint_builder
      )

    {_, parameter_shift} = Grad.value_and_grad(objective, params, mode: :parameter_shift)
    {value, grad, parameter_shift}
  end

  test "f64 gradients have correct phase and generator signs" do
    theta = 1.123456789012345
    params = Nx.tensor(theta, type: :f64)

    fixtures = [
      {fn t -> [qubits: 1] |> Circuit.new() |> Gates.rx(0, theta: t) end, :pauli_y, -:math.sin(theta), -:math.cos(theta)},
      {fn t -> [qubits: 1] |> Circuit.new() |> Gates.h(0) |> Gates.rz(0, theta: t) end, :pauli_y, :math.sin(theta),
       :math.cos(theta)},
      {fn t -> [qubits: 1] |> Circuit.new() |> Gates.ry(0, theta: t) end, :pauli_z, :math.cos(theta), -:math.sin(theta)}
    ]

    for {builder, observable, expected_value, expected_grad} <- fixtures do
      {value, grad, shifted} = gradient(builder, params, observable, 0, :f64)
      assert Nx.type(value) == {:f, 64}
      assert Nx.type(grad) == {:f, 64}
      assert Nx.shape(grad) == Nx.shape(params)
      assert_in_delta Nx.to_number(value), expected_value, @f64_tol
      assert_in_delta Nx.to_number(grad), expected_grad, @f64_tol
      assert_in_delta Nx.to_number(grad), Nx.to_number(shifted), @shift_tol
    end
  end

  test "reverse evolution agrees with independent f64 shifts at all wires and Pauli observables" do
    builder = fn p ->
      [qubits: 3]
      |> Circuit.new()
      |> Gates.h(0)
      |> Gates.rx(2, theta: p[0])
      |> Gates.y(1)
      |> Gates.cnot(control: 2, target: 0)
      |> Gates.rz(0, theta: p[1])
      |> Gates.x(2)
      |> Gates.z(0)
      |> Gates.cnot(control: 0, target: 1)
      |> Gates.ry(1, theta: p[2])
      |> Gates.h(2)
    end

    for angles <- [[0.347123456789, -1.67123456789, 2.123456789], [-1.7, 0.4, -2.2]],
        observable <- [:pauli_x, :pauli_y, :pauli_z],
        wire <- 0..2 do
      params = Nx.tensor(angles, type: :f64)
      {_value, actual, expected} = gradient(builder, params, observable, wire, :f64)
      assert Nx.shape(actual) == {3}

      for {a, e} <- Enum.zip(Nx.to_flat_list(actual), Nx.to_flat_list(expected)) do
        assert_in_delta a, e, @shift_tol
      end
    end
  end

  test "omitted precision retains accuracy for f64 input parameters" do
    theta = Nx.tensor(0.913456789012345, type: :f64)

    builder = fn t ->
      [qubits: 1] |> Circuit.new() |> Gates.rx(0, theta: t) |> Map.put(:measurement, %{observable: :pauli_z, wire: 0})
    end

    objective = fn t -> Circuit.expectation(builder.(t), observable: :pauli_z, wire: 0, precision: :f64) end

    {_, grad} = Grad.value_and_grad(objective, theta, mode: :adjoint, circuit_builder: builder)
    assert_in_delta Nx.to_number(grad), -:math.sin(Nx.to_number(theta)), @f64_tol
  end

  test "default and explicit f32 remain consistent" do
    params = Nx.tensor(0.713, type: :f32)
    builder = fn t -> [qubits: 2] |> Circuit.new() |> Gates.rx(1, theta: t) |> Gates.cnot(control: 1, target: 0) end
    objective = fn t -> Circuit.expectation(builder.(t), observable: :pauli_z, wire: 0) end
    adjoint_builder = fn t -> t |> builder.() |> Map.put(:measurement, %{observable: :pauli_z, wire: 0}) end

    {_, default} = Grad.value_and_grad(objective, params, mode: :adjoint, circuit_builder: adjoint_builder)
    {_value, explicit, _shift} = gradient(builder, params, :pauli_z, 0, :f32)
    assert Nx.type(default) == {:f, 64}
    assert Nx.to_binary(default) == Nx.to_binary(explicit)
    assert_in_delta Nx.to_number(default), -:math.sin(Nx.to_number(params)), 1.0e-6
  end

  test "a builder's f64 rotation retains implicit promotion with f32 input" do
    params = Nx.tensor(0.713, type: :f32)

    builder = fn t ->
      [qubits: 1]
      |> Circuit.new()
      |> Gates.rx(0, theta: Nx.as_type(t, :f64))
      |> Map.put(:measurement, %{observable: :pauli_y, wire: 0})
    end

    objective = fn t -> Circuit.expectation(builder.(t), observable: :pauli_y, wire: 0, precision: :f64) end

    {_, grad} = Grad.value_and_grad(objective, params, mode: :adjoint, circuit_builder: builder)
    assert_in_delta Nx.to_number(grad), -:math.cos(Nx.to_number(params)), @f64_tol
  end

  test "gate-local adjoint can evolve a wide asymmetric CNOT without a dense matrix" do
    # Use a width that would make embedding a dense complex gate matrix
    # prohibitively expensive.
    params = Nx.tensor(0.37, type: :f64)

    builder = fn t ->
      [qubits: 16] |> Circuit.new() |> Gates.ry(15, theta: t) |> Gates.cnot(control: 15, target: 0)
    end

    adjoint_builder = fn t -> t |> builder.() |> Map.put(:measurement, %{observable: :pauli_z, wire: 0}) end
    # The objective is deliberately constant to isolate the adjoint path.
    {_, grad} =
      Grad.value_and_grad(fn _ -> Nx.tensor(0.0, type: :f64) end, params,
        mode: :adjoint,
        precision: :f64,
        circuit_builder: adjoint_builder
      )

    assert_in_delta Nx.to_number(grad), -:math.sin(0.37), @f64_tol
  end

  test "deep inverse reconstruction agrees with the analytic composed rotation" do
    for {precision, depth, tolerance} <- [{:f32, 24, 1.0e-6}, {:f64, 96, @shift_tol}] do
      params =
        0..(depth - 1)
        |> Enum.map(fn i -> 0.09 * :math.cos(i * 0.31) + 0.03 end)
        |> Nx.tensor(type: precision)

      builder = fn p ->
        0..(depth - 1)
        |> Enum.reduce(Circuit.new(qubits: 1), fn i, circuit ->
          Gates.ry(circuit, 0, theta: p[i])
        end)
        |> Map.put(:measurement, %{observable: :pauli_z, wire: 0})
      end

      objective = fn p -> Circuit.expectation(builder.(p), observable: :pauli_z, wire: 0, precision: precision) end

      {_value, grad} =
        Grad.value_and_grad(objective, params, mode: :adjoint, precision: precision, circuit_builder: builder)

      expected = -:math.sin(Enum.sum(Nx.to_flat_list(params)))

      for g <- Nx.to_flat_list(grad), do: assert_in_delta(g, expected, tolerance)
    end
  end

  test "unknown adjoint precision is rejected explicitly" do
    builder = fn t ->
      [qubits: 1] |> Circuit.new() |> Gates.ry(0, theta: t) |> Map.put(:measurement, %{observable: :pauli_z, wire: 0})
    end

    error =
      assert_raise Error, fn ->
        Grad.value_and_grad(fn t -> t end, Nx.tensor(0.3),
          mode: :adjoint,
          precision: :f16,
          circuit_builder: builder
        )
      end

    assert error.code == :unsupported_precision
  end

  test "one positional parameter remains required per rotation gate" do
    builder = fn t ->
      [qubits: 1]
      |> Circuit.new()
      |> Gates.rx(0, theta: t)
      |> Gates.ry(0, theta: t)
      |> Map.put(:measurement, %{observable: :pauli_z, wire: 0})
    end

    error =
      assert_raise Error, fn ->
        Grad.value_and_grad(fn t -> t end, Nx.tensor(0.3), mode: :adjoint, circuit_builder: builder)
      end

    assert error.code == :adjoint_parameter_mismatch
  end
end
