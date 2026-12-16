`default_nettype none
`timescale 1ns/1ns

// DEVICE CONTROL REGISTER
// The host's configuration register. Before launching a kernel the host writes
// the kernel's thread count here; the dispatcher reads it to work out how many
// blocks to hand out.
//
// Writes are ignored while `lock` is high. The GPU ties `lock` to "kernel
// running" (start && !done), so thread_count cannot change under the
// dispatcher's feet mid-kernel.
module dcr (
    input  wire       clock,
    input  wire       reset,

    // Host write port
    input  wire       write_enable,      // Host: latch write_data this cycle
    input  wire [7:0] write_data,        // Value to store

    input  wire       lock,              // High while a kernel runs: ignore writes

    // Configuration out
    output wire [7:0] thread_count       // Total threads in the next/current kernel
);

    reg [7:0] device_control_register;

    assign thread_count = device_control_register;

    always @(posedge clock) begin
        if (reset) begin
            device_control_register <= 8'd0;
        end else if (write_enable && !lock) begin
            device_control_register <= write_data;
        end
    end

endmodule
