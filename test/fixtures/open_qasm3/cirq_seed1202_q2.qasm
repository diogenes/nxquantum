OPENQASM 3.0;
include "stdgates.inc";


// Qubits: [q(0), q(1)]
qubit[2] q;


h q[0];
rx(pi*0.15199272826944302) q[0];
ry(pi*-0.6904824745595526) q[1];
rz(pi*0.8502446595885675) q[1];
cx q[1],q[0];
x q[0];
y q[0];
z q[1];
swap q[0],q[1];
rz(pi*0.07565252640196188) q[0];
x q[1];
cx q[0],q[1];
swap q[1],q[0];
ry(pi*0.676319004912448) q[0];
z q[0];
swap q[0],q[1];
