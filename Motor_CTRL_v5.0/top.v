`include "config.vh"
// AD7606 + motors. v5.0: Hall count, pot MANUAL bang-bang, AUTO PID via T.
// LCD path removed from synth (LUT budget); pins held idle.
// Pots on the 5 V regulator rail, Hall on 3.3 V, AD7606 at +-5 V.
// PWM: A, N, P, Q, F, G open loop. MANUAL → pot target. AUTO → Sensor PID.
// B / RESET / pause / cmd 0: active brake 11 (no coast).
// Serial Lab 206 on pins 17 (TX) and 18 (RX), CFG_BAUD 8N1.
// All tunable constants live in config.vh.
module top (
    input  wire clk,
    input  wire btn0_n,
    input  wire btn1_n,
    input  wire adc_busy,
    input  wire adc_dout,
    input  wire uart_rx,
    output wire adc_convst,
    output wire adc_convstb,
    output wire adc_reset,
    output wire adc_cs,
    output wire adc_sclk,
    output wire pwm_x_in1,
    output wire pwm_x_in2,
    output wire pwm_y_in1,
    output wire pwm_y_in2,
    output wire lcd_resetn,
    output wire lcd_clk,
    output wire lcd_cs,
    output wire lcd_rs,
    output wire lcd_data,
    output wire led,
    output wire uart_tx
);
    wire        pause_toggle;
    wire        paused;
    wire        adc_idle;
    wire        regs_valid;
    wire        sample_done;
    wire        fmt_idle = 1'b1;   // LCD/format_scan not synthesized
    wire [2:0]  adc_status;
    wire        probe_busy;
    wire        probe_dout;
    wire [15:0] conv_cnt;

    wire [15:0] ch0, ch1, ch2, ch3, ch4, ch5, ch6, ch7;

    wire [19:0] x_sens, y_sens, x_tgt, y_tgt;
    wire        x_moved, y_moved;

    wire [1:0]  mode;
    wire [19:0] pc_x, pc_y;
    wire        x_arm, y_arm;
    wire        x_zero_p, y_zero_p, x_final_p, y_final_p, rst_p, lock_p;

    wire signed [9:0] pwr_a, pwr_b, q_pot, rep_a, rep_b;
    wire [15:0] q_n, f_app;
    wire [7:0]  f_k, f_pos, f_neg;
    wire [19:0] g_tgt;
    wire        q_go_x, q_go_y, f_is, g_is, in_reset, ord_p, inv_x, inv_y;
    wire        q_busy, f_busy, f_done, x_stl, y_stl, pwm_err, ms_tick;
    wire signed [9:0] x_cmd, y_cmd, pid_x, pid_y;
    wire signed [2:0] x_edge, y_edge;
    wire [4:0]  x_vel, y_vel;
    wire        x_pol, y_pol;
    wire        pid_settled;
    wire        auto_en = (mode == 2'd3);

    wire        adc_go, map_go, fmt_go, snap_lcd;
    reg         map_idle = 1'b1;

    assign adc_convstb = adc_convst;
    assign led         = paused ? 1'b0 : ~conv_cnt[0];
    // LCD held quiet: frees ~1k+ LUT4 so F fits the GW1NR-9.
    assign lcd_resetn  = 1'b0;
    assign lcd_clk     = 1'b0;
    assign lcd_cs      = 1'b1;
    assign lcd_rs      = 1'b0;
    assign lcd_data    = 1'b0;

    drive u_drv (
        .clk      (clk),
        .paused   (paused),
        .mode     (mode),
        .in_reset (in_reset),
        .pwr_a    (pwr_a),
        .pwr_b    (pwr_b),
        .inv_x    (inv_x),
        .inv_y    (inv_y),
        .man_a    (x_cmd),
        .man_b    (y_cmd),
        .pid_a    (pid_x),
        .pid_b    (pid_y),
        .q_go_x   (q_go_x),
        .q_go_y   (q_go_y),
        .q_pot    (q_pot),
        .q_n      (q_n),
        .f_is     (f_is),
        .f_k      (f_k),
        .g_is     (g_is),
        .g_tgt    (g_tgt),
        .x_sens   (x_sens),
        .y_sens   (y_sens),
        .x_edge   (x_edge),
        .y_edge   (y_edge),
        .ord_p    (ord_p),
        .rst_p    (rst_p),
        .x_moved  (x_moved),
        .y_moved  (y_moved),
        .x_in1    (pwm_x_in1),
        .x_in2    (pwm_x_in2),
        .y_in1    (pwm_y_in1),
        .y_in2    (pwm_y_in2),
        .rep_a    (rep_a),
        .rep_b    (rep_b),
        .q_busy   (q_busy),
        .f_busy   (f_busy),
        .f_done   (f_done),
        .f_app    (f_app),
        .f_pos    (f_pos),
        .f_neg    (f_neg),
        .x_stl    (x_stl),
        .y_stl    (y_stl),
        .err      (pwm_err),
        .ms_tick  (ms_tick)
    );

    btn_sync u_btn (
        .clk          (clk),
        .btn0_n       (btn0_n),
        .btn1_n       (btn1_n),
        .pause_toggle (pause_toggle)
    );

    pause_reg u_pause (
        .clk          (clk),
        .pause_toggle (pause_toggle),
        .paused       (paused)
    );

    orch u_orch (
        .clk      (clk),
        .paused   (paused),
        .adc_idle (adc_idle),
        .adc_done (sample_done),
        .map_idle (map_idle),
        .fmt_idle (fmt_idle),
        .adc_go   (adc_go),
        .map_go   (map_go),
        .fmt_go   (fmt_go),
        .snap_pwm (),
        .snap_lcd (snap_lcd),
        .pwm_en   ()
    );

    adc_master u_adc (
        .clk         (clk),
        .start       (adc_go),
        .paused      (paused),
        .adc_busy    (adc_busy),
        .adc_dout    (adc_dout),
        .adc_convst  (adc_convst),
        .adc_reset   (adc_reset),
        .adc_cs      (adc_cs),
        .adc_sclk    (adc_sclk),
        .idle        (adc_idle),
        .regs_valid  (regs_valid),
        .sample_done (sample_done),
        .status      (adc_status),
        .busy_s      (),
        .dout_s      (),
        .probe_busy  (probe_busy),
        .probe_dout  (probe_dout),
        .conv_cnt    (conv_cnt),
        .ch0         (ch0),
        .ch1         (ch1),
        .ch2         (ch2),
        .ch3         (ch3),
        .ch4         (ch4),
        .ch5         (ch5),
        .ch6         (ch6),
        .ch7         (ch7)
    );

    // format_scan / text_pwm / lcd_master omitted (serial + motors only).

    // Pots: V3 -> X (ch2), V4 -> Y (ch3).
    // X hears V7/V8 (ch6/ch7). Y hears V5/V6 (ch4/ch5).
    motion u_mot (
        .clk    (clk),
        .conv   (sample_done),
        .tick   (ms_tick),
        .mode   (mode),
        .tgt_x  (pc_x),
        .tgt_y  (pc_y),
        .x_zero (x_zero_p),
        .x_final(x_final_p),
        .y_zero (y_zero_p),
        .y_final(y_final_p),
        .clr    (rst_p),
        .lock   (lock_p),
        .pot_x  (ch2),
        .pot_y  (ch3),
        .xa     (ch6),
        .xb     (ch7),
        .ya     (ch4),
        .yb     (ch5),
        .x_sens (x_sens),
        .x_tgt  (x_tgt),
        .x_moved(x_moved),
        .x_arm  (x_arm),
        .x_cmd  (x_cmd),
        .y_sens (y_sens),
        .y_tgt  (y_tgt),
        .y_moved(y_moved),
        .y_arm  (y_arm),
        .y_cmd  (y_cmd),
        .x_edge (x_edge),
        .y_edge (y_edge),
        .x_vel  (x_vel),
        .y_vel  (y_vel),
        .x_pol  (x_pol),
        .y_pol  (y_pol)
    );

    // AUTO PID: umax from T px/py (pwr_a/pwr_b). Axis with 0 % stays braked.
    pid_pos u_pid (
        .clk     (clk),
        .tick    (ms_tick),
        .en_x    (auto_en && (pwr_a != 10'sd0)),
        .en_y    (auto_en && (pwr_b != 10'sd0)),
        .x_sens  (x_sens),
        .y_sens  (y_sens),
        .x_tgt   (x_tgt),
        .y_tgt   (y_tgt),
        .umax_x  (pwr_a),
        .umax_y  (pwr_b),
        .x_vel   (x_vel),
        .y_vel   (y_vel),
        .x_pol   (x_pol),
        .y_pol   (y_pol),
        .x_cmd   (pid_x),
        .y_cmd   (pid_y),
        .settled (pid_settled)
    );

    com_ctrl u_com (
        .clk       (clk),
        .rx        (uart_rx),
        .tx        (uart_tx),
        .rep_a     (rep_a),
        .rep_b     (rep_b),
        .sensor1   (x_sens),
        .sensor2   (y_sens),
        .pot_a     (x_tgt),
        .pot_b     (y_tgt),
        .x_dig     (),
        .y_dig     (),
        .in_gate_a (1'b1),
        .in_gate_b (1'b1),
        .x_arm     (x_arm),
        .y_arm     (y_arm),
        .mode      (mode),
        .pwr_a     (pwr_a),
        .pwr_b     (pwr_b),
        .tgt_x     (pc_x),
        .tgt_y     (pc_y),
        .inv_x     (inv_x),
        .inv_y     (inv_y),
        .x_zero_p  (x_zero_p),
        .y_zero_p  (y_zero_p),
        .x_final_p (x_final_p),
        .y_final_p (y_final_p),
        .rst_p     (rst_p),
        .lock_p    (lock_p),
        .q_busy    (q_busy),
        .q_go_x    (q_go_x),
        .q_go_y    (q_go_y),
        .q_pot     (q_pot),
        .q_n       (q_n),
        .f_is      (f_is),
        .f_k       (f_k),
        .g_is      (g_is),
        .g_tgt     (g_tgt),
        .f_busy    (f_busy),
        .f_done    (f_done),
        .f_app     (f_app),
        .f_pos     (f_pos),
        .f_neg     (f_neg),
        .in_reset  (in_reset),
        .ord_p     (ord_p)
    );

    always @(posedge clk) begin
        if (map_go)
            map_idle <= 1'b0;
        else
            map_idle <= 1'b1;
    end
endmodule
