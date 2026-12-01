// Software License Agreement

// The software supplied herewith by Analogue Enterprises Limited (the "Company”),
// the Analogue Pocket Framework (“APF”), is provided and licensed to you, the
// Company's customer, solely for use in designing, testing and creating
// applications for use with Company's Products or Services.  The software is
// owned by the Company and/or its licensors, and is protected under applicable
// laws, including, but not limited to, U.S. copyright law. All rights are
// reserved. By using the APF code you are agreeing to the terms of the End User
// License Agreement (“EULA”) located at [https://www.analogue.link/pocket-eula]
// and incorporated herein by reference. To the extent any use of the APF requires
// application of the MIT License or the GNU General Public License and terms of
// this APF Software License Agreement and EULA are inconsistent with such license,
// the applicable terms of the MIT License or the GNU General Public License, as
// applicable, will prevail.

// THE SOFTWARE IS PROVIDED "AS-IS" AND WE EXPRESSLY DISCLAIM ANY IMPLIED
// WARRANTIES TO THE FULLEST EXTENT PROVIDED BY LAW, INCLUDING BUT NOT LIMITED TO,
// ANY WARRANTY OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, TITLE OR
// NON-INFRINGEMENT. TO THE EXTENT APPLICABLE LAWS PROHIBIT TERMS OF USE FROM
// DISCLAIMING ANY IMPLIED WARRANTY, SUCH IMPLIED WARRANTY SHALL BE LIMITED TO THE
// MINIMUM WARRANTY PERIOD REQUIRED BY LAW, AND IF NO SUCH PERIOD IS REQUIRED,
// THEN THIRTY (30) DAYS FROM FIRST USE OF THE SOFTWARE. WE CANNOT GUARANTEE AND
// DO NOT PROMISE ANY SPECIFIC RESULTS FROM USE OF THE SOFTWARE. WITHOUT LIMITING
// THE FOREGOING, WE DO NOT WARRANT THAT THE SOFTWARE WILL BE UNINTERRUPTED OR
// ERROR-FREE.  IN NO EVENT WILL WE BE LIABLE TO YOU OR ANY OTHER PERSON FOR ANY
// INDIRECT, CONSEQUENTIAL, EXEMPLARY, INCIDENTAL, SPECIAL OR PUNITIVE DAMAGES,
// INCLUDING BUT NOT LIMITED TO, LOST PROFITS ARISING OUT OF YOUR USE, OR
// INABILITY TO USE, THE SOFTWARE, EVEN IF WE HAVE BEEN ADVISED OF THE POSSIBILITY
// OF SUCH DAMAGES. UNDER NO CIRCUMSTANCES SHALL OUR LIABILITY TO YOU FOR ANY
// CLAIM OR CAUSE OF ACTION WHATSOEVER, AND REGARDLESS OF THE FORM OF THE ACTION,
// WHETHER ARISING IN CONTRACT, TORT OR OTHERWISE, EXCEED THE AMOUNT PAID BY YOU
// TO US, IF ANY, DURING THE 90 DAY PERIOD IMMEDIATELY PRECEDING THE DATE ON WHICH
// YOU FIRST ASSERT ANY SUCH CLAIM. THE FOREGOING LIMITATIONS SHALL APPLY TO THE
// FULLEST EXTENT PERMITTED BY APPLICABLE LAW.
//
// pad controller
// 2020-08-17 Analogue
// NDS_Pocket, for room (same words on the wire, sim/apf/pad_eq.sh): the auto-poll counter is the heartbeat's low
// half; the rx timeout counts auto-poll periods (31-32 of them, was 2^21 clocks: ~28 ms either way); a sent word
// is picked by tr_bit from its two constants, no shift register; words are taken from the receive shift register.
//

module io_pad_controller (

input   wire            clk,
input   wire            reset_n,
input   wire    [18:0]  heartbeat_cnt,  // NDS_Pocket (room): apf_top's reset counter, free-running from 0 like the copy here was

inout   reg             pad_1wire,

output  reg     [31:0]  cont1_key,
output  reg     [31:0]  cont2_key,
output  reg     [31:0]  cont3_key,
output  reg     [31:0]  cont4_key,
output  reg     [31:0]  cont1_joy,
output  reg     [31:0]  cont2_joy,
output  reg     [31:0]  cont3_joy,
output  reg     [31:0]  cont4_joy,
output  reg     [15:0]  cont1_trig,
output  reg     [15:0]  cont2_trig,
output  reg     [15:0]  cont3_trig,
output  reg     [15:0]  cont4_trig,

output  reg             rx_timed_out
);

    wire        reset_n_s;
synch_3 s00(reset_n, reset_n_s, clk);

    wire        pad_1wire_s, pad_1wire_r, pad_1wire_f;
synch_3 s01(pad_1wire, pad_1wire_s, clk, pad_1wire_r, pad_1wire_f);


//
// protocol fsm
//

    reg [4:0]   rx_timeout; // ~28ms, in auto-poll periods

    reg         auto_poll_queue;

    reg         heartbeat_queue;
    // heartbeat_cnt (an input, apf_top's count[18:0]): 7ms; its low 16 bits are the auto poll's 882us
    wire        auto_poll_end = &heartbeat_cnt[15:0];


    localparam  ST_RESET        = 'd0;
    localparam  ST_IDLE         = 'd1;
    localparam  ST_RX_BUTTON_1  = 'd2;
    localparam  ST_RX_BUTTON_2  = 'd3;
    localparam  ST_TX_SCALER    = 'd4;
    localparam  ST_END_TX       = 'd5;

    reg [3:0]   state;
    reg [3:0]   cnt;

always @(posedge clk) begin
    tx_word_start <= 0;


    // increment rx timeout, override and reset when idle below
    if(auto_poll_end) rx_timeout <= rx_timeout + 1'b1;

    case(state)
    ST_RESET: begin
        reset_tr_n <= 0;
        rx_timed_out <= 0;

        if(auto_poll_end && &rx_timeout[3:0]) begin
            state <= ST_IDLE;
        end
    end
    ST_IDLE: begin
        // idle state
        reset_tr_n <= 1;
        rx_timeout <= 0;
        cnt <= 0;
        if(auto_poll_queue) begin
            auto_poll_queue <= 0;

            tx_word_start <= 1;
            tx_word_hb <= 0;

            state <= ST_RX_BUTTON_1;
        end else if(heartbeat_queue) begin
            heartbeat_queue <= 0;

            tx_word_start <= 1;
            tx_word_hb <= 1;

            state <= ST_END_TX;
        end
    end
    // receive button words
    ST_RX_BUTTON_1: begin
        if(tx_word_done) begin
            state <= ST_RX_BUTTON_2;
        end
    end
    ST_RX_BUTTON_2: begin
        if(rx_word_done) begin
            cnt <= cnt + 1'b1;
            case(cnt)
            0: cont1_key <= rx_word_shift;
            // (NDS_Pocket, room: core_top_ds reads cont1_joy[10:8] and [2:0] only ORed, nds_controls' left-stick
            // "value % 8 != 0": bits 8 and 0 hold those ORs and 10:9, 2:1 stay 0, 4 flops fewer)
`ifdef IPM_JOYOR_MUT
            1: cont1_joy <= {rx_word_shift[31:11], 2'b00, |rx_word_shift[10:9], rx_word_shift[7:3], 2'b00, |rx_word_shift[2:0]};
`else
            1: cont1_joy <= {rx_word_shift[31:11], 2'b00, |rx_word_shift[10:8], rx_word_shift[7:3], 2'b00, |rx_word_shift[2:0]};
`endif
            2: cont1_trig <= rx_word_shift[15:0];

            3: cont2_key <= rx_word_shift;
            4: cont2_joy <= rx_word_shift;
            5: cont2_trig <= rx_word_shift[15:0];

            6: cont3_key <= rx_word_shift;
            7: cont3_joy <= rx_word_shift;
            8: cont3_trig <= rx_word_shift[15:0];

            9: cont4_key <= rx_word_shift;
            10: cont4_joy <= rx_word_shift;
            11: begin
                cont4_trig <= rx_word_shift[15:0];
                state <= ST_IDLE;
            end
            endcase
        end
    end
    // do nothing
    ST_END_TX: begin
        // done sending, idle again
        if(tx_word_done) begin
            state <= ST_IDLE;
        end
    end
    endcase


    if(auto_poll_end) begin
        auto_poll_queue <= 1;
    end
    if(&heartbeat_cnt) begin
        heartbeat_queue <= 1;
    end

    if(auto_poll_end && &rx_timeout) begin
        // reset protocol FSM which will also reset t/r engine
        rx_timed_out <= 1;
        rx_timeout <= 0;
        state <= ST_RESET;
    end

    if(~reset_n_s) begin
        state <= ST_RESET;
    end
end





//
// word receive/transmit engine
//
    reg         reset_tr_n;
    localparam  BITLEN = 60;

    reg [7:0]   tr_cnt;
    reg [5:0]   tr_bit;

    reg         rx_word_done;
    reg [31:0]  rx_word_shift;

    // (room: no copy of tx_word_start for its rising edge: it is a one-clock pulse, raised in ST_IDLE, which leaves
    // ST_IDLE in the same clock, so it is never high two clocks running)
    reg         tx_word_start;
    reg         tx_word_done;
    reg         tx_word_hb;     // the heartbeat 4AFE0000, else the poll 4A10000C
    // the word's bit tr_bit, from bit 31
    wire [31:0] tx_word = tx_word_hb ? 32'h4AFE0000 : 32'h4A10000C;
    wire        tx_bit  = tx_word[5'd31 - tr_bit[4:0]];


    localparam  TR_IDLE         = 'd1;
    localparam  TR_TX_START     = 'd2;
    localparam  TR_TX_CONTINUE  = 'd3;
    localparam  TR_TX_DONE      = 'd4;
    localparam  TR_RX_START     = 'd5;
    localparam  TR_RX_WAITEDGE  = 'd6;
    localparam  TR_RX_DONE      = 'd7;

    reg [3:0]   tr_state;
    // a bit's last clock: BITLEN-1 when sending, BITLEN*5/6 when receiving
`ifdef IPM_BITEND_MUT
    wire        tr_bit_end = tr_state == TR_TX_CONTINUE && tr_cnt == BITLEN-2 || tr_state == TR_RX_START && tr_cnt == BITLEN*5/6;
`else
    wire        tr_bit_end = tr_state == TR_TX_CONTINUE && tr_cnt == BITLEN-1 || tr_state == TR_RX_START && tr_cnt == BITLEN*5/6;
`endif

always @(posedge clk) begin

    rx_word_done <= 0;
    tx_word_done <= 0;

    case(tr_state)
    TR_IDLE: begin
        pad_1wire <= 1'bZ;

`ifdef IPM_TXSTART_MUT
        if(tx_word_start & ~tx_word_hb) begin
`else
        if(tx_word_start) begin
`endif
            // transmit word
            tr_state <= TR_TX_START;
        end

        if(pad_1wire_f) begin
            // receive word
            tr_state <= TR_RX_START;
        end
    end

    // transmit 32bit
    TR_TX_START: begin
        // insert delay
        if(&tr_cnt) begin
            // drive from tristate(high) to explicitly high to prevent glitching
            pad_1wire <= 1'b1;
            tr_state <= TR_TX_CONTINUE;
        end
    end
    TR_TX_CONTINUE: begin
        case(tr_cnt)
        0: begin
            pad_1wire <= 1'b0;
        end
        (BITLEN/3): begin
            pad_1wire <= tx_bit;
        end
        (BITLEN*2/3): begin
            pad_1wire <= 1'b1;
        end
        (BITLEN-1): begin
            if(tr_bit == 31) begin
                tr_state <= TR_TX_DONE;
            end
        end
        endcase
    end
    TR_TX_DONE: begin
        tx_word_done <= 1;
        tr_state <= TR_IDLE;
    end

    // receive 32bit
    TR_RX_START: begin
        case(tr_cnt)
        (BITLEN/2-4): begin
            rx_word_shift <= {rx_word_shift[30:0], pad_1wire_s};
        end
        (BITLEN*5/6): begin
            // wait for next falling edge
            tr_state <= TR_RX_WAITEDGE;
            if(tr_bit == 31) begin
                // if this is bit32, don't wait and finish
                tr_state <= TR_RX_DONE;
            end
        end
        endcase
    end
    TR_RX_WAITEDGE: begin
        if(pad_1wire_f) begin
            tr_state <= TR_RX_START;
        end
    end
    TR_RX_DONE: begin
        rx_word_done <= 1;
        tr_state <= TR_IDLE;
    end

    default: begin
        tr_state <= TR_IDLE;
    end
    endcase

    // the bit timer and bit count (room: one clear and one count enable for all states, not an assignment per state):
    // tr_cnt counts in TX_START, TX_CONTINUE and RX_START and clears in TR_IDLE and at a bit's end, where tr_bit counts
    if(tr_state == TR_IDLE || tr_bit_end) tr_cnt <= 0;
    else if(tr_state == TR_TX_START || tr_state == TR_TX_CONTINUE || tr_state == TR_RX_START) tr_cnt <= tr_cnt + 1'b1;
    if(tr_state == TR_IDLE) tr_bit <= 0;
    else if(tr_bit_end) tr_bit <= tr_bit + 1'b1;

    if(~reset_n_s | ~reset_tr_n) tr_state <= TR_IDLE;
end

endmodule
