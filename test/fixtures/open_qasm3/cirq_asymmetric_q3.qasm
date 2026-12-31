OPENQASM 3.0;
include "stdgates.inc";


// Qubits: [q(0), q(1), q(2)]
qubit[3] q;


x q[2];
h q[0];
cx q[2],q[1];
y q[1];
swap q[0],q[2];
x q[0];
