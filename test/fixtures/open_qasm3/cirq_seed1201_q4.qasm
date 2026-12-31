OPENQASM 3.0;
include "stdgates.inc";


// Qubits: [q(0), q(1), q(2), q(3)]
qubit[4] q;


h q[0];
rx(pi*-0.0797956999736109) q[2];
ry(pi*0.700315775671445) q[2];
rz(pi*0.41179875673086613) q[2];
cx q[3],q[1];
x q[2];
y q[1];
z q[3];
swap q[1],q[0];
h q[0];
h q[0];
y q[1];
y q[1];
cx q[0],q[1];
rz(pi*0.7559371034552551) q[2];
x q[2];
