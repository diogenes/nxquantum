Feature: OpenQASM 3 interop subset
  As a quantum researcher
  I want to import and export supported circuit programs
  So that another framework's circuit can be executed without silently changing its meaning

  Scenario: Import a rotation and preserve terminal measurement intent
    Given a supported OpenQASM 3 rotation with terminal identity measurement
    When I import and execute the circuit in deterministic float64 mode
    Then the Pauli X expectation is 1 within 1e-12
    And exporting the imported circuit preserves full register terminal measurement

  Scenario: Reject a nonterminal measurement instead of dropping it
    Given an OpenQASM 3 circuit with a gate after measurement
    When I import the OpenQASM 3 circuit
    Then the importer reports an unsupported measurement at line 6
