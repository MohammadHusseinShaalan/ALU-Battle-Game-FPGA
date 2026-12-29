// input_mux.v - BLOCK: Input source selector / combiner (IR Remote + Laptop CV).
// Controlled by slide switch SW[1] (synchronized inside with 2 flip-flops):
//   SW[1] = 0 : Original IR-only mode (UART CV input gated off; zero interference)
//   SW[1] = 1 : Hand-CV mode enabled alongside IR remote (so players can enter
//               numbers by hand and confirm via laptop Enter/Space OR IR Play)
module input_mux (
    input  wire       clk,
    input  wire       rst,
    input  wire       cv_en_sw,       // raw SW[1] slide switch
    // From ir_input
    input  wire       ir_num_pulse,
    input  wire       ir_play_pulse,
    input  wire       ir_back_pulse,
    input  wire [3:0] ir_digit,
    // From cv_input
    input  wire       cv_num_pulse,
    input  wire       cv_play_pulse,
    input  wire       cv_back_pulse,
    input  wire [3:0] cv_digit,
    // Unified outputs to game_fsm
    output wire       num_pulse,
    output wire       play_pulse,
    output wire       back_pulse,
    output wire [3:0] digit
);
    // 2-FF synchronizer for slide switch SW[1]
    reg en_s1, en_s2;
    initial begin
        en_s1 = 1'b0;
        en_s2 = 1'b0;
    end

    always @(posedge clk) begin
        if (rst) begin
            en_s1 <= 1'b0;
            en_s2 <= 1'b0;
        end else begin
            en_s1 <= cv_en_sw;
            en_s2 <= en_s1;
        end
    end

    wire cv_en     = en_s2;
    wire cv_num_g  = cv_en && cv_num_pulse;
    wire cv_play_g = cv_en && cv_play_pulse;
    wire cv_back_g = cv_en && cv_back_pulse;

    assign num_pulse  = cv_num_g  || ir_num_pulse;
    assign play_pulse = cv_play_g || ir_play_pulse;
    assign back_pulse = cv_back_g || ir_back_pulse;
    assign digit      = cv_num_g  ? cv_digit : ir_digit;
endmodule
