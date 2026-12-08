// faults for the checks of tb/tb_scan_pat3.v, written by scripts/fault_sim.py
task fault_on(input integer k);
    case (k)
        0: force dut.\net18001  = 1'b1;
        1: force dut.\net6099  = 1'b1;
        2: force dut.\_02752_  = 1'b1;
        3: force dut.\_12339_  = 1'b1;
        4: force dut.\_07088_  = 1'b0;
        default: ;
    endcase
endtask
task fault_off(input integer k);
    case (k)
        0: release dut.\net18001 ;
        1: release dut.\net6099 ;
        2: release dut.\_02752_ ;
        3: release dut.\_12339_ ;
        4: release dut.\_07088_ ;
        default: ;
    endcase
endtask
