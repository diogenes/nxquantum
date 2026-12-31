OPENQASM 3.0;
include "stdgates.inc";


// Qubits: [q(0), q(1)]
qubit[2] q;


h q[0];
rx(pi*0.4451190043728653) q[1];
ry(pi*-0.5181101686196197) q[0];
rz(pi*0.15010442752965308) q[0];
cx q[1],q[0];
x q[1];
y q[1];
z q[0];
swap q[1],q[0];
rz(pi*0.5668082945951703) q[1];
y q[0];
cx q[1],q[0];
y q[1];
x q[0];
ry(pi*0.06938989321301235) q[0];
y q[0];
