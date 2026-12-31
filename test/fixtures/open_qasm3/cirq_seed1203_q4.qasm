OPENQASM 3.0;
include "stdgates.inc";


// Qubits: [q(0), q(1), q(2), q(3)]
qubit[4] q;


h q[1];
rx(pi*-0.5707561981672258) q[2];
ry(pi*0.18939963796294337) q[2];
rz(pi*-0.3761703182144737) q[0];
cx q[0],q[1];
x q[1];
y q[1];
z q[1];
swap q[0],q[1];
h q[1];
h q[0];
x q[0];
ry(pi*0.225079030663641) q[1];
h q[1];
h q[3];
rz(pi*0.800972928192805) q[1];
