`include "config.vh"
// Both DRV8871 from the com_ctrl orders: one timebase, one pwm_drv per
// bridge (its own pins), one burst counter for both (one Q or F at a time).
//   PWM mode (A, N, P, Q, F) drives at the ordered %.
//   MANUAL drives at man_a/man_b (pot bang-bang). AUTO drives at pid_a/pid_b
//   (position PID). BRAKE / in_reset / pause / cmd 0 → active brake 11
//   (no coast). Pause halts pwm_drv at once; cmd 0 brakes on period boundary.
//   Open-loop A/Q/F/G still run in RESET (cal / safe_q).
//   Q: q_n driving periods at q_pot on one axis. Any other order, pause,
//   or a stall of that axis ends it.
//   F: same periods (f_is with the q_go pulse). k = 0 runs all of them;
//   k > 0 stops launching periods once that many Hall edges (x_edge /
//   y_edge, sign is the direction) have been seen. The period already
//   started still finishes: the quantum is one PWM period, and the off
//   part of it is brake 11 inside pwm_drv. Stall does not end F.
//   G: same periods (g_is with q_go); cuts when Sensor hits g_tgt
//   (absolute count). Direction from start Sensor vs target. Safety
//   timeout is q_n. Shares F's BRAKE_MS + f_done pulse.
//   After the last driving period, F/G waits BRAKE_MS and pulses f_done.
//   Wake, legal() and the reversal 11 are the same path as Q.
// rep_a/rep_b: % applied, for PotenciaA/B. 0 when stalled or paused.
module drive #(
    parameter integer TICK     = `CFG_CLK_HZ / 1000,
    parameter integer BRAKE_MS = `CFG_BRAKE_MS
) (
    input  wire              clk,
    input  wire              paused,
    input  wire [1:0]        mode,
    input  wire              in_reset,
    input  wire signed [9:0] pwr_a,
    input  wire signed [9:0] pwr_b,
    input  wire              inv_x,
    input  wire              inv_y,
    input  wire signed [9:0] man_a,
    input  wire signed [9:0] man_b,
    input  wire signed [9:0] pid_a,
    input  wire signed [9:0] pid_b,
    input  wire              q_go_x,
    input  wire              q_go_y,
    input  wire signed [9:0] q_pot,
    input  wire [15:0]       q_n,
    input  wire              f_is,             // with q_go: this burst is F
    input  wire [7:0]        f_k,              // 0 = do not cut on Hall; max 255
    input  wire              g_is,             // with q_go: goto absolute Sensor
    input  wire [19:0]       g_tgt,
    input  wire [19:0]       x_sens,
    input  wire [19:0]       y_sens,
    input  wire signed [2:0] x_edge,
    input  wire signed [2:0] y_edge,
    input  wire              ord_p,
    input  wire              rst_p,
    input  wire              x_moved,
    input  wire              y_moved,
    output wire              x_in1,
    output wire              x_in2,
    output wire              y_in1,
    output wire              y_in2,
    output wire signed [9:0] rep_a,
    output wire signed [9:0] rep_b,
    output wire              q_busy,
    output wire              f_busy,
    output reg               f_done,
    output reg  [15:0]       f_app,
    output reg  [7:0]        f_pos,
    output reg  [7:0]        f_neg,
    output wire              x_stl,
    output wire              y_stl,
    output wire              err,
    output wire              ms_tick
);
    localparam [1:0] M_MAN = 2'd0;
    localparam [1:0] M_PWM = 2'd1;
    localparam [1:0] M_BRK = 2'd2;
    localparam [1:0] M_AUTO = 2'd3;
    localparam [1:0] PH_IDLE = 2'd0, PH_RUN = 2'd1, PH_TAIL = 2'd2, PH_SET = 2'd3;
    localparam [7:0] BRAKE_W = BRAKE_MS;

    wire [9:0]  cnt_x, cnt_y;
    wire        x_took, y_took, x_err, y_err;
    reg  [14:0] ms_c  = 15'd0;
    reg         tick  = 1'b0;
    reg  [15:0] q_cnt   = 16'd0;
    reg         q_y     = 1'b0;
    reg         f_act   = 1'b0;
    reg         g_act   = 1'b0;
    reg         g_up    = 1'b0;
    reg  [19:0] g_tgt_q = 20'd0;
    reg  [7:0]  f_k_q   = 8'd0;
    reg  [1:0]  f_ph    = PH_IDLE;
    reg  [7:0]  f_ms    = 8'd0;

    wire              go_q      = (q_go_x || q_go_y) && !paused;
    wire              burst_is  = f_is || g_is;
    wire signed [2:0] f_ev      = q_y ? y_edge : x_edge;
    wire [2:0]        f_abs     = f_ev[2] ? (~f_ev[2:0] + 3'd1) : f_ev[2:0];
    wire [8:0]        f_pos_n   = {1'b0, f_pos} + {6'd0, f_abs};
    wire [8:0]        f_neg_n   = {1'b0, f_neg} + {6'd0, f_abs};
    wire [8:0]        f_sum     = {1'b0, f_pos} + {1'b0, f_neg};
    wire              f_hit     = f_act && !g_act && (f_k_q != 8'd0) &&
                                  (f_sum >= {1'b0, f_k_q});
    wire [19:0]       g_sens    = q_y ? y_sens : x_sens;
    wire              g_hit     = g_act && (g_up ? (g_sens >= g_tgt_q)
                                                : (g_sens <= g_tgt_q));
    wire              cut_hit   = f_hit || g_hit;
    wire              stall_now = q_y ? y_stl : x_stl;
    wire              f_edge_bd = ((q_y ? cnt_y : cnt_x) == 10'd0);

    initial begin
        f_done = 1'b0;
        f_app  = 16'd0;
        f_pos  = 8'd0;
        f_neg  = 8'd0;
    end

    always @(posedge clk) begin
        f_done <= 1'b0;
        tick   <= (ms_c == TICK - 1);
        ms_c   <= (ms_c == TICK - 1) ? 15'd0 : ms_c + 15'd1;

        // Edges count through the burst and the settle window. A new F/G
        // clears them on the same cycle the burst is armed.
        if (go_q && burst_is) begin
            f_pos <= 8'd0;
            f_neg <= 8'd0;
        end else if (f_act && (f_ev != 3'sd0)) begin
            if (f_ev[2])
                f_neg <= f_neg_n[8] ? 8'hFF : f_neg_n[7:0];
            else
                f_pos <= f_pos_n[8] ? 8'hFF : f_pos_n[7:0];
        end

        if (go_q) begin
            q_cnt   <= q_n;
            q_y     <= q_go_y;
            f_k_q   <= f_k;
            f_app   <= 16'd0;
            f_act   <= burst_is;
            g_act   <= g_is;
            g_tgt_q <= g_tgt;
            g_up    <= ((q_go_y ? y_sens : x_sens) < g_tgt);
            f_ph    <= burst_is ? PH_RUN : PH_IDLE;
        end else if (paused || ord_p || (!f_act && stall_now)) begin
            q_cnt <= 16'd0;
            f_act <= 1'b0;
            g_act <= 1'b0;
            f_ph  <= PH_IDLE;
        end else begin
            // F k-edges or G Sensor target stop the next launch. The
            // period already taken still runs and counts as applied.
            if (f_act && cut_hit && (f_ph == PH_RUN))
                q_cnt <= 16'd0;
            else if ((x_took || y_took) && (q_cnt != 16'd0))
                q_cnt <= q_cnt - 16'd1;

            if (f_act && (x_took || y_took) && (q_cnt != 16'd0)) begin
                f_app <= f_app + 16'd1;
                if ((q_cnt == 16'd1) || cut_hit)
                    f_ph <= PH_TAIL;
            end else if (f_act && cut_hit && (f_ph == PH_RUN))
                f_ph <= PH_TAIL;
        end

        // TAIL waits until the committed period ends (next boundary, q_cnt
        // already 0, pwm_drv loads 11). Then BRAKE_MS before f_done.
        if (!(paused || ord_p || go_q) && f_act && (f_ph == PH_TAIL) &&
            f_edge_bd && (q_cnt == 16'd0)) begin
            f_ph <= PH_SET;
            f_ms <= BRAKE_W;
        end else if (!(paused || ord_p || go_q) && f_act &&
                     (f_ph == PH_SET) && tick) begin
            if (f_ms <= 8'd1) begin
                f_done <= 1'b1;
                f_act  <= 1'b0;
                g_act  <= 1'b0;
                f_ph   <= PH_IDLE;
            end else
                f_ms <= f_ms - 8'd1;
        end
    end

    // AUTO uses PID cmds; MANUAL uses pot bang-bang; PWM open-loop; else 0.
    // in_reset forces brake regardless of mode (port was dead in v4).
    wire              pos    = (mode == M_MAN) || (mode == M_AUTO);
    wire signed [9:0] pos_a  = (mode == M_AUTO) ? pid_a : man_a;
    wire signed [9:0] pos_b  = (mode == M_AUTO) ? pid_b : man_b;
    wire signed [9:0] cmd_x  = in_reset ? 10'sd0 :
                               (mode == M_PWM) ? pwr_a : pos ? pos_a : 10'sd0;
    wire signed [9:0] cmd_y  = in_reset ? 10'sd0 :
                               (mode == M_PWM) ? pwr_b : pos ? pos_b : 10'sd0;
    // Never coast from drive: disabled / idle / RESET → brake 11.
    wire              q_on   = (q_cnt != 16'd0);
    wire              q_x_on = q_on && !q_y;
    wire              q_y_on = q_on && q_y;

    assign rep_a  = (paused || x_stl) ? 10'sd0 : q_x_on ? q_pot : cmd_x;
    assign rep_b  = (paused || y_stl) ? 10'sd0 : q_y_on ? q_pot : cmd_y;
    assign q_busy = q_on;
    assign f_busy = (f_ph != PH_IDLE);
    assign err    = x_err || y_err;
    assign ms_tick = tick;

    pwm_timer u_tim (
        .clk   (clk),
        .cnt_x (cnt_x),
        .cnt_y (cnt_y)
    );

    // coast never asserted: idle / cmd 0 → brake via mag==0 in pwm_drv.
    // halt is pause only (RESET must still allow A/Q/F open-loop).
    pwm_drv u_px (
        .clk       (clk),
        .cnt       (cnt_x),
        .halt      (paused || in_reset),
        .coast     (1'b0),
        .cmd       (cmd_x),
        .q_on      (q_x_on),
        .q_cmd     (q_pot),
        .inv       (inv_x),
        .edge_seen (x_moved),
        .tick      (tick),
        .clr_stall (ord_p || pos || f_act || in_reset),
        .clr_err   (rst_p),
        .in1       (x_in1),
        .in2       (x_in2),
        .q_took    (x_took),
        .stalled   (x_stl),
        .err       (x_err)
    );

    pwm_drv u_py (
        .clk       (clk),
        .cnt       (cnt_y),
        .halt      (paused || in_reset),
        .coast     (1'b0),
        .cmd       (cmd_y),
        .q_on      (q_y_on),
        .q_cmd     (q_pot),
        .inv       (inv_y),
        .edge_seen (y_moved),
        .tick      (tick),
        .clr_stall (ord_p || pos || f_act || in_reset),
        .clr_err   (rst_p),
        .in1       (y_in1),
        .in2       (y_in2),
        .q_took    (y_took),
        .stalled   (y_stl),
        .err       (y_err)
    );
endmodule
