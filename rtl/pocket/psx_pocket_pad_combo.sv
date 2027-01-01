// SPDX-License-Identifier: MIT
// Drop-in for psx_pocket_pad (same module name; extra ports) that adds Select
// combos for the handheld, which only has L and R. While Select is held, each
// key enabled in combo_enable (L, R, Y, A, X, B) is held back from the game and
// reported on combos[] instead. The default layout (buttons[]) routes
//   Select+L = L2, Select+R = R2, Select+Y (Square) = L3, Select+A (Circle) = R3;
// prepare --shoulder-setting routes combos[] through menu settings instead.
// Select itself is held back so a combo never shows the game a Select press:
// a short tap reaches the game as a pulse when Select is released (a press
// shorter than the brush window is dropped: the Pocket's Select sits under
// the D-pad thumb, and a brush stretched to a full pulse opened Resident
// Evil's option screen while walking, 2026-10-17), and Select
// held alone longer than the hold window passes through (combos then end
// until Select is released). With every combo disabled, Select passes
// straight through. START with Select is no combo either: from the moment both are down until Select comes up,
// Select and every key pass to the game, so the DS games' L + R + START + SELECT soft reset reaches them in any
// order (NDS_Pocket 2026-12-18). A docked controller's own L2/R2/L3/R3 bits pass through
// (docked[] carries them alone). Button levels are independent bits,
// synchronized into the free-running CPU clock as in psx_pocket_pad;
// combo_enable must already be in clk1x. dpad_combo_enable does the same for
// the four D-pad directions together (dpad_combos: up, down, left, right;
// prepare --stick-settings), tie it low otherwise. (NDS_Pocket 2026-12-24: with it START is a combo too, start_combo, kept from the
// game until START comes up; the soft reset's four keys together still end the combos and pass.)
// dpad_pass (NDS_Pocket 2026-12-24): the D-pad is no combo now and reaches the game, so a direction pressed under SELECT (or in the
// same frame) lets SELECT through at once, not after the hold window: games and cheats with SELECT + the D-pad. A direction held from
// before SELECT (walking) does not, nor one after a combo: SELECT + L and the others stay combos.
// The same for a face button that is no combo (NDS_Pocket 2026-12-28): SELECT + X reaches the game at once.
// A, B, X, Y or a direction held from before SELECT stays the game's until it comes up, and is no combo: the car keeps going while
// SELECT + L swaps the screens. Pressed anew under SELECT it is one, as is one pressed in the same DS frame as SELECT. L, R and START
// are combos in either order. (ollisulopuisto, openfpga-NintendoDS pull request 25, 2026-12-29)
module psx_pocket_pad #(
    // (NDS_Pocket: in DS frames, not openfpga-PlayStation's 2^25, 2^22, 2^20 clocks: at clk_bus's 33.5 MHz the same times within a frame)
    parameter HOLD_BITS=6,  // 2^6 frames: 1.07 s, time to reach L/R/Y/A
    parameter TAP_BITS=3,   // tap pulse: 2^3 frames, 134 ms, several frames of pad polls
    parameter BRUSH_BITS=1  // shorter Select presses are no tap: 33 ms, two frames
) (
    input wire clk1x,reset_n,input wire [15:0] apf_keys,
    input wire tick,                 // one pulse per DS frame: the timer's step
    input wire [5:0] combo_enable,   // L, R, Y, A, X, B
    input wire dpad_combo_enable,
    input wire y_combo_enable,       // Y, pressed while SELECT is down, is a combo of its own, kept from the game until it comes up (Fast Forward, NDS_Pocket
                                     // 2026-12-28; combo_enable's Y is 0 then)
    input wire dpad_pass,
    output wire [15:0] buttons,
    output wire [5:0] combos,
    output wire [3:0] dpad_combos,   // up, down, left, right
    output wire start_combo,
    output wire y_combo,
    output wire [3:0] docked         // L2, R2, L3, R3 of a docked controller
);
    localparam A=4,B=5,X=6,Y=7,L1=8,R1=9,L2=10,R2=11,L3=12,R3=13,SELECT=14;
    (* async_reg="true" *) reg [15:0] keys_meta=0,keys_cpu=0;
    reg [3:0] dpad_d=0,face_d=0;     // (face: Y, X, B, A)
    reg [3:0] early_f=0,early_d=0;   // the face buttons (Y, X, B, A) and directions down since before SELECT
    reg held=0,combo=0,passed=0,tap=0,start_kept=0,y_kept=0;
    reg [HOLD_BITS-1:0] timer=0;
    wire select=keys_cpu[SELECT];
    wire start=keys_cpu[15];
    wire brush=timer<(64'd1<<BRUSH_BITS); // Select held shorter than the brush window
    wire st_en=dpad_combo_enable;
    wire enabled=|combo_enable|st_en|y_combo_enable;
    wire modifier=select&!passed&enabled;
    wire [5:0] keys={keys_cpu[B],keys_cpu[X],keys_cpu[A],keys_cpu[Y],keys_cpu[R1],keys_cpu[L1]};
    wire [5:0] early={early_f[1],early_f[2],early_f[0],early_f[3],2'b00};
    wire [5:0] keys_c=keys&~early;                             // the ones that can be combos
    wire [3:0] dpad_c=keys_cpu[3:0]&~early_d;
    wire combo_key=|(keys_c&combo_enable)|(|dpad_c&dpad_combo_enable)|(start&st_en)|y_combo;
    wire start_pass=start&(!st_en|keys_cpu[L1]&keys_cpu[R1]);  // the combos end
    assign y_combo=keys_cpu[Y]&!passed&(y_combo_enable&modifier&!face_d[3]|y_kept);
    wire dpad_go=(dpad_pass&|(keys_cpu[3:0]&~dpad_d)||(keys_cpu[Y:A]&~face_d))&!combo_key;    // a direction, or a face button, just pressed that is no combo
    wire dpad_held=dpad_combo_enable&modifier;
    wire st_held=st_en&modifier;
    wire [5:0] held_back=combo_enable&{6{modifier}};
    always @(posedge clk1x or negedge reset_n) begin
        if(!reset_n) begin
            keys_meta<=0;keys_cpu<=0;held<=0;combo<=0;passed<=0;tap<=0;timer<=0;start_kept<=0;y_kept<=0;dpad_d<=0;face_d<=0;early_f<=0;early_d<=0;
        end else begin
            dpad_d<=keys_cpu[3:0];face_d<=keys_cpu[Y:A];
            early_f<=keys_cpu[Y:A]&(early_f|{4{!select&tick}});early_d<=keys_cpu[3:0]&(early_d|{4{!select&tick}});
            y_kept<=y_combo;
            start_kept<=start&!passed&(st_held|start_kept);
            keys_meta<=apf_keys;keys_cpu<=keys_meta;held<=select;
            if(select&!held) begin
                combo<=0;passed<=dpad_go;tap<=0;timer<=0;
            end else if(select) begin
                if(start_pass|dpad_go&!combo) passed<=1;
                if(combo_key&!passed) combo<=1;
                if(!combo&!combo_key&!passed&tick) begin
                    timer<=timer+1'b1;
                    if(&timer) passed<=1;
                end
            end else if(held) begin
                if(!combo&!passed&!brush) tap<=1;
                timer<=0;
                passed<=0;
            end else if(tap&tick) begin
                timer<=timer+1'b1;
                if(&timer[TAP_BITS-1:0]) tap<=0;
            end
        end
    end
    assign combos=keys_c&held_back;
    assign dpad_combos=dpad_c&{4{dpad_held}};
    assign docked=keys_cpu[R3:L2];
    assign buttons[3:0]=keys_cpu[3:0]&({4{!dpad_held}}|early_d);
    assign buttons[A]=keys_cpu[A]&(!held_back[3]|early[3]);
    assign buttons[B]=keys_cpu[B]&(!held_back[5]|early[5]);
    assign buttons[X]=keys_cpu[X]&(!held_back[4]|early[4]);
    assign buttons[Y]=keys_cpu[Y]&(!held_back[2]|early[2])&!y_combo;
    assign buttons[L1]=keys_cpu[L1]&!held_back[0];
    assign buttons[R1]=keys_cpu[R1]&!held_back[1];
    assign buttons[L2]=keys_cpu[L2]|combos[0];
    assign buttons[R2]=keys_cpu[R2]|combos[1];
    assign buttons[L3]=keys_cpu[L3]|combos[2];
    assign buttons[R3]=keys_cpu[R3]|combos[3];
    assign buttons[SELECT]=enabled ? select&(passed|start_pass)|tap : select;
    assign start_combo=start&!passed&(st_held|start_kept);
    assign buttons[15]=start&!start_combo;
endmodule
