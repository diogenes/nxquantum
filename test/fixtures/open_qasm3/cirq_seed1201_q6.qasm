OPENQASM 3.0;
include "stdgates.inc";


// Qubits: [q(0), q(1), q(2), q(3), q(4), q(5)]
qubit[6] q;


h q[0];
rx(pi*0.3666711244045244) q[3];
ry(pi*0.11731027849038678) q[0];
rz(pi*-0.22315096357440978) q[5];
cx q[0],q[2];
x q[4];
y q[4];
z q[5];
swap q[1],q[3];
rz(pi*-0.49717872070949565) q[3];
h q[2];
y q[0];
swap q[3],q[4];
y q[1];
y q[3];
rz(pi*0.03973815740180171) q[1];
