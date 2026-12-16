`default_nettype none
`timescale 1ns/1ns

// DEVICE CONTROL REGISTER TESTBENCH
// Checks reset, a normal host write, that writes are ignored while locked,
// that the value holds when write_enable is low, and that reset clears it.
module dcr_tb;
    reg        clock;
    reg        reset;
    reg        write_enable;
    reg  [7:0] write_data;
    reg        lock;
    wire [7:0] thread_count;

    dcr uut (
        .clock        (clock),
        .reset        (reset),
        .write_enable (write_enable),
        .write_data   (write_data),
        .lock         (lock),
        .thread_count (thread_count)
    );

    // Clock: 10ns period
    always #5 clock = ~clock;

    integer tests_passed = 0;
    integer tests_failed = 0;

    task check_signal;
        input integer actual;
        input integer expected;
        input [511:0] label;
        begin
            if (actual === expected) begin
                $display("[PASS] %s", label);
                tests_passed = tests_passed + 1;
            end else begin
                $display("[FAIL] %s: expected %0d, got %0d", label, expected, actual);
                tests_failed = tests_failed + 1;
            end
        end
    endtask

    initial begin
        $dumpfile("dcr_tb.vcd");
        $dumpvars(0, dcr_tb);

        clock        = 0;
        reset        = 1;
        write_enable = 0;
        write_data   = 8'd0;
        lock         = 0;

        $display("\n========================================");
        $display("DCR Testbench Starting");
        $display("========================================\n");

        #20;
        check_signal(thread_count, 0, "Reset: thread_count = 0");
        reset = 0;

        // Normal write
        write_enable = 1; write_data = 8'd13;
        #10;
        write_enable = 0;
        check_signal(thread_count, 13, "Write 13 -> thread_count = 13");

        // Value holds without write_enable
        write_data = 8'd99;
        #30;
        check_signal(thread_count, 13, "No write_enable: value holds");

        // Writes ignored while locked (kernel running)
        lock = 1; write_enable = 1; write_data = 8'd200;
        #10;
        write_enable = 0;
        check_signal(thread_count, 13, "Locked: write ignored");

        // Unlocked again: writes work
        lock = 0; write_enable = 1; write_data = 8'd255;
        #10;
        write_enable = 0;
        check_signal(thread_count, 255, "Unlocked: write 255 accepted");

        // Reset clears
        reset = 1;
        #10;
        reset = 0;
        check_signal(thread_count, 0, "Reset clears thread_count");

        // ==========================================
        // Summary
        // ==========================================
        #20;
        $display("\n========================================");
        $display("Test Summary");
        $display("========================================");
        $display("Passed: %d", tests_passed);
        $display("Failed: %d", tests_failed);
        $display("========================================\n");

        if (tests_failed == 0)
            $display("ALL TESTS PASSED!\n");
        else
            $display("SOME TESTS FAILED!\n");

        $finish;
    end

endmodule
