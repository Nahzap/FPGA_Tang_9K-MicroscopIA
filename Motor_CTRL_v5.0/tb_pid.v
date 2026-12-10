`timescale 1ns/1ps
`include "config.vh"
// pid_pos: far from target → |cmd|>0; in GATE → 0; I does not explode when sat.
module tb_pid;
    reg clk = 0;
    always #18.518 clk = ~clk;

    localparam integer STEP = (2 * `CFG_HALL_TH) >> `CFG_HALL_SHIFT;
    localparam integer GATE_C = `CFG_GATE * STEP;
    localparam integer TK = 27000;   // 1 ms @ 27 MHz

    reg tick = 0;
    reg en_x = 1, en_y = 0;
    reg [19:0] sens = 20'd0, tgt = 20'd0;
    reg signed [9:0] umax = 10'sd20;
    reg [4:0] vel = 5'd0;
    reg pol = 1'b0;
    wire signed [9:0] cmd_x, cmd_y;
    wire settled;

    pid_pos dut (
        .clk(clk), .tick(tick),
        .en_x(en_x), .en_y(en_y),
        .x_sens(sens), .y_sens(20'd0),
        .x_tgt(tgt), .y_tgt(20'd0),
        .umax_x(umax), .umax_y(10'sd0),
        .x_vel(vel), .y_vel(5'd0),
        .x_pol(pol), .y_pol(1'b0),
        .x_cmd(cmd_x), .y_cmd(cmd_y),
        .settled(settled)
    );

    integer fails = 0;
    task check;
        input cond;
        input [255:0] msg;
        begin
            if (!cond) begin
                $display("FAIL %0s (cmd=%0d settled=%0b)", msg, cmd_x, settled);
                fails = fails + 1;
            end else
                $display("ok   %0s (cmd=%0d)", msg, cmd_x);
        end
    endtask

    task ms;
        integer i;
        begin
            tick = 1; @(posedge clk); tick = 0;
            for (i = 0; i < TK - 1; i = i + 1) @(posedge clk);
        end
    endtask

    integer k;
    initial begin
        // Far below target: positive cmd (pol=0).
        sens = 20'd0;
        tgt  = 50 * STEP;
        umax = 10'sd20;
        repeat (3) ms;
        check(cmd_x > 10'sd0, "far below → +cmd");
        check(cmd_x <= umax, "cmd capped at umax");

        // Inside GATE: brake.
        sens = tgt;
        repeat (3) ms;
        check(cmd_x == 10'sd0, "at target → cmd 0");
        check(settled == 1'b1, "settled at GATE");

        // Slightly above GATE band still drives.
        sens = tgt - (GATE_C + STEP);
        repeat (3) ms;
        check(cmd_x > 10'sd0, "outside GATE → drive");

        // Anti-windup: sit saturated many ms; I must not run away forever.
        // After return near target, cmd should settle to 0 within tens of ms.
        sens = 20'd0;
        tgt  = 200 * STEP;
        for (k = 0; k < 200; k = k + 1) ms;
        check(cmd_x == umax || cmd_x == -umax || (cmd_x != 0), "still driving while far");
        sens = tgt;
        for (k = 0; k < 40; k = k + 1) ms;
        check(cmd_x == 10'sd0, "after long sat, at tgt → 0 (no windup hang)");

        // umax 0 → brake even if far.
        sens = 20'd0;
        tgt  = 100 * STEP;
        umax = 10'sd0;
        repeat (3) ms;
        check(cmd_x == 10'sd0, "umax=0 → brake");

        if (fails == 0) $display("PASS");
        else begin
            $display("FAILS %0d", fails);
            $display("FAIL");
        end
        $finish;
    end
endmodule
