`include "config.vh"
// AUTO position PID — 3-stage pipeline, no muls (GW1NR-9 timing).
// Gains fixed as shifts: P=e<<1, I=i>>4, D=-vel (CFG_PID_* defaults).
module pid_axis #(
    parameter integer STEP  = (2 * `CFG_HALL_TH) >> `CFG_HALL_SHIFT,
    parameter integer GATE  = `CFG_GATE,
    parameter integer I_MAX = `CFG_PID_I_MAX
) (
    input  wire              clk,
    input  wire              tick,
    input  wire              en,
    input  wire [19:0]       sens,
    input  wire [19:0]       tgt,
    input  wire signed [9:0] umax,
    input  wire [4:0]        vel,
    input  wire              pol,
    output reg  signed [9:0] cmd,
    output reg               settled
);
    localparam [19:0] GATE_C = GATE * STEP;

    // ---- stage 0: input regs ----
    reg [19:0]        sens_r, tgt_r;
    reg signed [9:0]  umax_r;
    reg [4:0]         vel_r;
    reg               pol_r, en_r, tick_r;

    // ---- stage 1: error ----
    reg signed [15:0] e_s_r;
    reg               in_gate_r;
    reg [6:0]         lim_r;
    reg [4:0]         vel_r1;
    reg               pol_r1, en_r1, tick_r1;

    // ---- stage 2: u ----
    reg signed [15:0] u_pol_r;
    reg               no_drv_r, freeze_r, in_gate_r2, en_r2, tick_r2;
    reg signed [15:0] e_s_r2;

    reg signed [15:0] i_acc;
    reg               hold_rev;

    initial begin
        sens_r = 0; tgt_r = 0; umax_r = 0; vel_r = 0;
        pol_r = 0; en_r = 0; tick_r = 0;
        e_s_r = 0; in_gate_r = 0; lim_r = 0;
        vel_r1 = 0; pol_r1 = 0; en_r1 = 0; tick_r1 = 0;
        u_pol_r = 0; no_drv_r = 1; freeze_r = 1;
        in_gate_r2 = 0; en_r2 = 0; tick_r2 = 0; e_s_r2 = 0;
        i_acc = 0; hold_rev = 0; cmd = 0; settled = 0;
    end

    always @(posedge clk) begin
        // S0
        sens_r <= sens;
        tgt_r  <= tgt;
        umax_r <= umax;
        vel_r  <= vel;
        pol_r  <= pol;
        en_r   <= en;
        tick_r <= tick;

        // S1: error from S0 regs
        begin : s1
            reg signed [20:0] e_cnt;
            reg [19:0] e_abs;
            reg e_neg;
            e_cnt = {1'b0, tgt_r} - {1'b0, sens_r};
            e_neg = e_cnt[20];
            e_abs = e_neg ? (~e_cnt[19:0] + 20'd1) : e_cnt[19:0];
            e_s_r <= e_neg ? -$signed({2'b0, e_abs[19:6]}) : $signed({2'b0, e_abs[19:6]});
            in_gate_r <= (e_abs <= GATE_C);
            lim_r <= (umax_r[9] || (umax_r == 10'sd0)) ? 7'd0 :
                     (umax_r[6:0] > 7'd100) ? 7'd100 : umax_r[6:0];
            vel_r1 <= vel_r;
            pol_r1 <= pol_r;
            en_r1  <= en_r;
            tick_r1 <= tick_r;
        end

        // S2: control from S1 + i_acc
        begin : s2
            reg signed [15:0] p_t, i_t, d_t, u_pi, u_raw, lim_s, u_clip, u_pol;
            reg moving, opp, no_drv;
            p_t = e_s_r <<< 1;
            i_t = i_acc >>> 4;
            d_t = -$signed({11'b0, vel_r1});
            u_pi = p_t + i_t;
            u_raw = u_pi + (u_pi[15] ? -d_t : d_t);
            lim_s = {9'b0, lim_r};
            u_clip = (u_raw > lim_s) ? lim_s : (u_raw < -lim_s) ? -lim_s : u_raw;
            u_pol = pol_r1 ? -u_clip : u_clip;
            moving = (vel_r1 != 5'd0);
            opp = (cmd != 10'sd0) && (u_pol[15] != cmd[9]) && moving;
            no_drv = !en_r1 || (lim_r == 7'd0) || in_gate_r || hold_rev || (moving && opp);
            u_pol_r <= u_pol;
            no_drv_r <= no_drv;
            freeze_r <= no_drv || (u_raw > lim_s) || (u_raw < -lim_s);
            in_gate_r2 <= in_gate_r;
            en_r2 <= en_r1;
            tick_r2 <= tick_r1;
            e_s_r2 <= e_s_r;
            if (!en_r1)
                hold_rev <= 1'b0;
            else if (tick_r1) begin
                if (!moving)
                    hold_rev <= 1'b0;
                else if (opp)
                    hold_rev <= 1'b1;
            end
        end

        // S3: apply on delayed tick
        if (!en_r2) begin
            i_acc   <= 16'sd0;
            cmd     <= 10'sd0;
            settled <= 1'b0;
        end else if (tick_r2) begin
            settled <= in_gate_r2;
            cmd     <= no_drv_r ? 10'sd0 : u_pol_r[9:0];
            if (!freeze_r) begin
                if ((i_acc + e_s_r2) > $signed(I_MAX[15:0]))
                    i_acc <= I_MAX[15:0];
                else if ((i_acc + e_s_r2) < -$signed(I_MAX[15:0]))
                    i_acc <= -I_MAX[15:0];
                else
                    i_acc <= i_acc + e_s_r2;
            end
        end
    end
endmodule

module pid_pos (
    input  wire              clk,
    input  wire              tick,
    input  wire              en_x,
    input  wire              en_y,
    input  wire [19:0]       x_sens,
    input  wire [19:0]       y_sens,
    input  wire [19:0]       x_tgt,
    input  wire [19:0]       y_tgt,
    input  wire signed [9:0] umax_x,
    input  wire signed [9:0] umax_y,
    input  wire [4:0]        x_vel,
    input  wire [4:0]        y_vel,
    input  wire              x_pol,
    input  wire              y_pol,
    output wire signed [9:0] x_cmd,
    output wire signed [9:0] y_cmd,
    output wire              settled
);
    wire sx, sy;
    pid_axis u_x (
        .clk(clk), .tick(tick), .en(en_x),
        .sens(x_sens), .tgt(x_tgt), .umax(umax_x),
        .vel(x_vel), .pol(x_pol), .cmd(x_cmd), .settled(sx)
    );
    pid_axis u_y (
        .clk(clk), .tick(tick), .en(en_y),
        .sens(y_sens), .tgt(y_tgt), .umax(umax_y),
        .vel(y_vel), .pol(y_pol), .cmd(y_cmd), .settled(sy)
    );
    assign settled = (en_x ? sx : 1'b1) && (en_y ? sy : 1'b1);
endmodule
