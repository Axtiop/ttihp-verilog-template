module FSM #(
    parameter int unsigned NumGPIOS = 8
) (
    // Clock and reset
    input  logic clk,
    input  logic rst_ni,

    // I/O
    input  wire [NumGPIOS-1:0] gpio_i,
    output wire [NumGPIOS-1:0] gpio_oe,
    output wire [NumGPIOS-1:0] gpio_o,
    input  wire                clk_in1,
    output wire [4:0]          hspio_gpio_o,

    // Data
    input logic [7:0]  data_out_i,
    input logic        data_valid_i,

    // Boot status
    input logic        boot_finished_i,

    // Number of received words, saturating at 512
    input logic [8:0]  word_count_i,
    input logic        imem_load_i,
    input logic        dmem_load_i,

    output logic [127:0] isr_regs_o,
    output logic [7:0]   isr_push_o,

    output logic [7:0] and_mask_o,
    output logic [7:0] or_mask_o,
    output logic [7:0] xor_mask_o,

    output logic [7:0] mask_o,          // bit-select for modes 01..11 (1 = affected)
    output logic [7:0] rpc_trigger_o,   // RPC value that triggers injection
    output logic [7:0] current_rpc_o,   // current RPC
    output logic [7:0] level_o,         // forced value (mode 01), corruption probability /256 (mode 11)
    output logic [3:0] jitter_count_o,   // delay in cycles (mode 10), burst length-1 (mode 11)
    output logic       en_error_injection_o,

    input logic [4:0] error_inject_addr_i,
    input logic [7:0] error_inject_data_i,
    input logic       error_inject_valid_i
);

    // Stop everything while boot is not finished
    logic boot_reset_ns;
    assign boot_reset_ns = rst_ni & boot_finished_i;  

    // resynchronised I/Os to avoid metastability
    logic [NumGPIOS-1:0] gpio_io_2r;


    // =========================================================================
    // Types / constants
    // =========================================================================

    // -------------------------------------------------------------------------
    // Opcodes
    //
    // [15:14]
    //
    // 00 = JMP
    // 01 = WAIT
    // 10 = MOV
    // -------------------------------------------------------------------------

    localparam logic [1:0] OP_JMP  = 2'b00;
    localparam logic [1:0] OP_WAIT = 2'b01;
    localparam logic [1:0] OP_MOV  = 2'b10;
    localparam logic [1:0] OP_NOP  = 2'b11;


    // =========================================================================
    // Registers
    // =========================================================================

    logic [7:0] pc_r;

    // OSR
    logic [15:0] osr0_r;
    logic [15:0] osr1_r;
    logic [15:0] osr2_r;
    logic [15:0] osr3_r;
    logic [15:0] osr4_r;
    logic [15:0] osr5_r;
    logic [15:0] osr6_r;
    logic [15:0] osr7_r;
    logic [7:0] update_osr_r;

    // ISR
    logic [15:0] isr0_s;
    logic [15:0] isr1_s;
    logic [15:0] isr2_s;
    logic [15:0] isr3_s;
    logic [15:0] isr4_s;
    logic [15:0] isr5_s;
    logic [15:0] isr6_s;
    logic [15:0] isr7_s;
    
    assign isr_regs_o = {isr7_s, isr6_s, isr5_s, isr4_s, isr3_s, isr2_s, isr1_s, isr0_s};

    logic [7:0] isr_cpu_clear_r;
    logic [7:0] isr_cpu_push_r;

    // Other registers
    logic [7:0]  conf0_r;
    logic [15:0] conf1_r;
    logic [15:0] rgp_r;

    // 8 ISR configurations, indexed by ISR ID [6:4]
    logic [6:0] isr_configs_r [0:7];

    // =========================================================================
    // Instruction memory
    // =========================================================================
logic [127:0] dmem_r;

logic [15:0] instruction_s;

logic        imem_wr_en_s;
logic        imem_wr_byte_en_s;
logic [7:0]  imem_wr_addr_s;
logic [7:0]  imem_wr_data_s;

logic        imem_rd_en_s;
logic [7:0]  imem_rd_addr_s;

logic [15:0] imem_rdata_s;

logic        dmem_wr_en_s;
logic        dmem_wr_byte_en_s;
logic [7:0]  dmem_wr_addr_s;
logic [7:0]  dmem_wr_data_s;

logic        dmem_rd_en_s;
logic [7:0]  dmem_rd_addr_s;

logic [15:0] dmem_rdata_s;


// ------------------------------------------------------------
// IMEM write interface
// ------------------------------------------------------------

assign imem_wr_en_s      = !boot_finished_i && data_valid_i && imem_load_i;
assign imem_wr_byte_en_s = word_count_i[0];
assign imem_wr_addr_s    = word_count_i[8:1];
assign imem_wr_data_s    = data_out_i;

assign dmem_wr_en_s      = !boot_finished_i && data_valid_i && !imem_load_i && dmem_load_i;
assign dmem_wr_byte_en_s = word_count_i[0];
assign dmem_wr_addr_s    = word_count_i[8:1];
assign dmem_wr_data_s    = data_out_i;


// -----------------------------------------------------------
// HSPIO write interface 
// -----------------------------------------------------------
logic sram_wr_en_s;
logic sram_wr_byte_en_s;
logic [7:0] sram_wr_addr_s;
logic [7:0] sram_wr_data_s;

assign sram_wr_en_s      = !boot_finished_i && data_valid_i && !imem_load_i && !dmem_load_i;
assign sram_wr_byte_en_s = word_count_i[0];
assign sram_wr_addr_s    = word_count_i[8:1];
assign sram_wr_data_s    = data_out_i;

// ------------------------------------------------------------
// IMEM read interface
// ------------------------------------------------------------

assign imem_rd_en_s   = boot_finished_i;
assign imem_rd_addr_s = pc_r;
assign current_rpc_o = pc_r;

assign instruction_s = imem_rdata_s;


// ------------------------------------------------------------
// IMEM
// ------------------------------------------------------------

memwrapper_ram #(
    .ADDR_WIDTH(8),
    .DATA_WIDTH(16),
    .DEPTH(256)
) u_imem (
    .clk        (clk),
    .rst_ni     (rst_ni),

    // Write
    .wr_en_i      (imem_wr_en_s),
    .wr_byte_en_i (imem_wr_byte_en_s),
    .wr_addr_i    (imem_wr_addr_s),
    .wr_data_i    (imem_wr_data_s),

    // Read
    .rd_en_i      (imem_rd_en_s),
    .rd_addr_i    (imem_rd_addr_s),
    .rd_data_o    (imem_rdata_s)
);


// ------------------------------------------------------------
// DMEM
// ------------------------------------------------------------


memwrapper_ram #(
    .ADDR_WIDTH(8),
    .DATA_WIDTH(16),
    .DEPTH(256)
) u_dmem (
    .clk        (clk),
    .rst_ni     (rst_ni),

    // Write
    .wr_en_i      (dmem_wr_en_s),
    .wr_byte_en_i (dmem_wr_byte_en_s),
    .wr_addr_i    (dmem_wr_addr_s),
    .wr_data_i    (dmem_wr_data_s),

    // Read
    .rd_en_i      (dmem_rd_en_s),
    .rd_addr_i    (dmem_rd_addr_s),
    .rd_data_o    (dmem_rdata_s)
);

// ------------------------------------------------------------
// MOV slice loader: reads dmem_ram 16 bits at a time into dmem_r[127:0]
// ------------------------------------------------------------
// ------------------------------------------------------------
// MOV slice loader: reads dmem_ram 16 bits at a time into dmem_r[127:0]
// ------------------------------------------------------------
logic [4:0] addr_rd_dmem_r;  // slice address, valid with rd_dmem_req_r
logic       rd_dmem_req_r;   // one-cycle pulse: start a new slice read

logic [2:0] rd_cnt_r;        // next word index to request (after the first)
logic [4:0] slice_r;       // latched slice address
logic       mov_issue_r;     // still issuing reads
logic       rd_vld_r;        // dmem_rdata_s valid this cycle (1-cycle RAM latency)
logic [2:0] rd_idx_r;      // word index of the data arriving

wire mov_busy_s  = mov_issue_r || rd_vld_r;
wire mov_start_s = rd_dmem_req_r && !mov_busy_s;   // request while busy is ignored

// RAM read port, driven only by this loader
assign dmem_rd_en_s   = mov_start_s || mov_issue_r;
assign dmem_rd_addr_s = mov_start_s ? {addr_rd_dmem_r, 3'd0}
                                : {slice_r,      rd_cnt_r};

always_ff @(posedge clk or negedge rst_ni) begin
    if (!rst_ni) begin
        dmem_r      <= '0;
        rd_cnt_r    <= '0;
        slice_r   <= '0;
        mov_issue_r <= 1'b0;
        rd_vld_r    <= 1'b0;
        rd_idx_r  <= '0;
    end
    else if (boot_finished_i) begin
        // Match the RAM's one-cycle read latency
        rd_vld_r   <= dmem_rd_en_s;
        rd_idx_r <= mov_start_s ? 3'd0 : rd_cnt_r;

        // Store the word that arrives this cycle
        if (rd_vld_r)
            dmem_r[16*rd_idx_r +: 16] <= dmem_rdata_s;

        if (mov_start_s) begin
            slice_r   <= addr_rd_dmem_r;
            rd_cnt_r    <= 3'd1;        // word 0 is read this cycle
            mov_issue_r <= 1'b1;
        end
        else if (mov_issue_r) begin
            rd_cnt_r <= rd_cnt_r + 3'd1;
            if (rd_cnt_r == 3'd7)
                mov_issue_r <= 1'b0;
        end
    end
end

    // =========================================================================
    // Instruction decode
    // =========================================================================

    logic [1:0] opcode_s;
    logic wait_active_r;
    logic jump_active_r;
    assign opcode_s = jump_active_r ? OP_NOP :
                    wait_active_r ? OP_WAIT :
                    instruction_s[15:14];


    // -------------------------------------------------------------------------
    // JMP fields
    //
    // 15:14 = opcode_s
    // 13:12 = RES
    // 11:8  = COND
    // 7:0   = Address
    // -------------------------------------------------------------------------

    logic [2:0]  jmp_cond_s;
    logic [7:0]  jmp_address_s;

    assign jmp_cond_s    = instruction_s[10:8];
    assign jmp_address_s = instruction_s[7:0];


    // -------------------------------------------------------------------------
    // WAIT fields
    //
    // 15:14 = opcode_s
    // 13:11 = RES
    // 10    = Pol
    // 9:8   = src
    // 7:0   = Imm
    // -------------------------------------------------------------------------

    logic       wait_pol_s;
    logic [1:0] wait_src_s;
    logic [7:0] wait_imm_s;
    logic       wait_pol_r;
    logic [1:0] wait_src_r;
    logic [7:0] wait_imm_r;
    logic [7:0] wait_count_r;

    assign wait_pol_s = wait_active_r ? wait_pol_r : instruction_s[10];
    assign wait_src_s = wait_active_r ? wait_src_r : instruction_s[9:8];
    assign wait_imm_s = wait_active_r ? wait_imm_r : instruction_s[7:0];

    // -------------------------------------------------------------------------
    // MOV fields
    //
    // 15:14 = opcode_s
    // 13    = Imm
    // 12:10 = Op
    // 9:7   = Dest
    // 6:0   = src/Imm
    // -------------------------------------------------------------------------

    logic       mov_op_s;
    logic [4:0] mov_dest_s;
    logic [2:0] mov_word_s;
    logic [4:0] mov_slice_s;
    logic [7:0] isr_shift_on_mov_r;

    assign mov_op_s      = instruction_s[13];
    assign mov_dest_s    = instruction_s[12:8];
    assign mov_slice_s   = instruction_s[4:0];
    assign mov_word_s  = mov_op_s ? 3'b000 : instruction_s[7:5];
    

    // =========================================================================
    // MOV source data
    // =========================================================================
    //
    // The source is an IMEM address.
    //
    // Since the address field is currently only 7 bits, this accesses:
    //
    //     IMEM[0x00 ... 0x7F]
    //
    // The remaining IMEM addresses can be used by other mechanisms if desired.
    //
    // =========================================================================

    logic [15:0] mov_data0_s;
    logic [15:0] mov_data1_s;
    logic [15:0] mov_data2_s;
    logic [15:0] mov_data3_s;
    logic [15:0] mov_data4_s;
    logic [15:0] mov_data5_s;
    logic [15:0] mov_data6_s;
    logic [15:0] mov_data7_s;


    assign mov_data0_s = dmem_r[mov_word_s*16 +:16];
    assign mov_data1_s = dmem_r[31:16];
    assign mov_data2_s = dmem_r[47:32];
    assign mov_data3_s = dmem_r[63:48];
    assign mov_data4_s = dmem_r[79:64];
    assign mov_data5_s = dmem_r[95:80];
    assign mov_data6_s = dmem_r[111:96];
    assign mov_data7_s = dmem_r[127:112];


    // =========================================================================
    // Register destination encoding
    // =========================================================================

    localparam logic [4:0] DEST_OSR0  = 5'd0;
    localparam logic [4:0] DEST_OSR1  = 5'd1;
    localparam logic [4:0] DEST_OSR2  = 5'd2;
    localparam logic [4:0] DEST_OSR3  = 5'd3;
    localparam logic [4:0] DEST_OSR4  = 5'd4;
    localparam logic [4:0] DEST_OSR5  = 5'd5;
    localparam logic [4:0] DEST_OSR6  = 5'd6;
    localparam logic [4:0] DEST_OSR7  = 5'd7;
    
    localparam logic [4:0] DEST_CONF0 = 5'd16;
    localparam logic [4:0] DEST_CONF1 = 5'd17;
    localparam logic [4:0] DEST_CONF_ISRx = 5'd18;
    localparam logic [4:0] DEST_RGP   = 5'd19;
    localparam logic [4:0] DEST_MOV_DATA = 5'd20;

    localparam logic [4:0] DEST_AND_MASK = 5'd21;
    localparam logic [4:0] DEST_OR_MASK  = 5'd22;
    localparam logic [4:0] DEST_XOR_MASK = 5'd23;
    localparam logic [4:0] DEST_MASK     = 5'd24;
    localparam logic [4:0] DEST_RPC      = 5'd25;
    localparam logic [4:0] DEST_LEVEL    = 5'd26;
    localparam logic [4:0] DEST_JITTER   = 5'd27;

    localparam logic [4:0] DEST_HSPIO_START = 5'd28;
    localparam logic [4:0] DEST_HSPIO_END   = 5'd29;
    localparam logic [4:0] DEST_HSPIO = 5'd30;

    logic [2:0] hspio_r;
    logic [7:0] hspio_add_start_r;
    logic [7:0] hspio_add_end_r;
    logic transfer_data_out_s;
    logic clk_out1_en;
    logic clk_out1_pol;


    // =========================================================================
    // Sequential CPU
    // =========================================================================

    always_ff @(posedge clk or negedge boot_reset_ns) begin

        if (!boot_reset_ns) begin

            pc_r          <= 8'h00;
            wait_active_r <= 1'b0;
            jump_active_r <= 1'b0;
            update_osr_r  <= 8'h00;

            osr0_r   <= 16'h0000;
            osr1_r   <= 16'h0000;
            osr2_r   <= 16'h0000;
            osr3_r   <= 16'h0000;
            osr4_r   <= 16'h0000;
            osr5_r   <= 16'h0000;
            osr6_r   <= 16'h0000;
            osr7_r   <= 16'h0000;

            conf0_r       <= 8'hff;
            conf1_r       <= 16'h0000;
            for (int i = 0; i < 8; i++) begin
                isr_configs_r[i] <= '0;
            end
            rgp_r         <= 16'h0000;
            wait_count_r  <= 8'h00;
            isr_shift_on_mov_r <= 8'h00;

            hspio_add_start_r <= 8'h00;
            hspio_add_end_r   <= 8'h00;
            hspio_r           <= 3'd0;

            isr_cpu_clear_r <= 8'h00;
            isr_cpu_push_r  <= 8'h00;

            and_mask_o  <= 8'hFF;
            or_mask_o   <= 8'h00;
            xor_mask_o  <= 8'h00;
            mask_o      <= 8'h00;
            rpc_trigger_o  <= 8'h00;
            level_o        <= 8'h00;
            jitter_count_o <= 4'h0;
            en_error_injection_o <= 1'b0;

            rd_dmem_req_r  <= 1'b0;
            addr_rd_dmem_r <= 5'b00000;


        end
        else begin

            // Default: next instruction_s
            pc_r <= pc_r + 8'd1;
            update_osr_r <= 8'h00;
            isr_shift_on_mov_r <= 8'h00;
            jump_active_r <= 1'b0;
            if (wait_active_r) begin
                wait_pol_r <= wait_pol_r;
                wait_src_r <= wait_src_r;
                wait_imm_r <= wait_imm_r;
            end 
            else begin
                wait_pol_r <= wait_pol_s;
                wait_src_r <= wait_src_s;
                wait_imm_r <= wait_imm_s;
            end

            isr_cpu_clear_r    <= 8'h00; // One cycle long
            isr_cpu_push_r     <= 8'h00; // One cycle long

            rd_dmem_req_r <= 1'b0;
            case (opcode_s)

                // =============================================================
                // JMP
                // =============================================================

                OP_JMP: begin

                    case (jmp_cond_s)

                        // -------------------------------------------------------------
                        // 000: Unconditional jump
                        // -------------------------------------------------------------

                        3'b000: begin
                            pc_r <= jmp_address_s;
                            jump_active_r <= 1'b1;
                        end


                        // -------------------------------------------------------------
                        // 001: RGP0--
                        //
                        // Jump if RGP != 0.
                        // Check is performed BEFORE decrement.
                        //
                        // RGP == 0:
                        //     no jump
                        //     RGP remains 0
                        //
                        // RGP != 0:
                        //     decrement RGP
                        //     jump
                        // -------------------------------------------------------------

                        3'b001: begin
                            if (rgp_r != 16'h0000) begin
                                rgp_r <= rgp_r - 16'd1;
                                pc_r  <= jmp_address_s;
                                jump_active_r <= 1'b1;
                            end
                        end

                        // -------------------------------------------------------------
                        // Reserved conditions
                        // -------------------------------------------------------------

                        default: begin
                            // No jump.
                        end

                    endcase

                end


                // =============================================================
                // WAIT
                // =============================================================

                OP_WAIT: begin

                    case (wait_src_s)

                        
                        2'b00: begin

                            wait_active_r <= 1'b1;
                            // Wait/count mode
                            if (wait_count_r < wait_imm_s) begin
                                wait_count_r <= wait_count_r + 8'd1;
                                pc_r         <= pc_r;
                                wait_active_r <= 1'b1;
                            end
                            else begin
                                wait_count_r <= 8'h00;
                                wait_active_r <= 1'b0;
                                // pc_r already incremented above
                            end
                        end

                        2'b01: begin
                            // GPIO wait
                            //
                            // wait_imm_s = GPIO mask
                            // wait_pol_s = expected GPIO level
                            //
                            // For every bit where wait_imm_s == 1:
                            //     if GPIO == wait_pol_s
                            //         condition is satisfied -> leave WAIT
                            //
                            // If none of the selected GPIOs match:
                            //     stay on the WAIT instruction_s.

                            if (|(wait_imm_s & gpio_io_2r) && !wait_pol_s) begin
                                // At least one selected GPIO is 1.
                                // wait_pol_s == 0, so this isn't a match.
                                wait_active_r <= 1'b1;
                                pc_r <= pc_r;
                            end
                            else if (|((~wait_imm_s) & gpio_io_2r) && wait_pol_s) begin
                                // This isn't the desired masked comparison.
                                wait_active_r <= 1'b1;
                                pc_r <= pc_r;
                            end
                            else begin
                                wait_active_r <= 1'b0;
                            end

                        end

                        default: begin
                            // Other WAIT sources not implemented yet.
                            pc_r <= pc_r;
                        end

                    endcase

                end


                // =============================================================
                // MOV
                // =============================================================


                OP_MOV: begin

                    // ---------------------------------------------------------------------
                    // Special MOV operation:
                    //
                    // conf1_r[7:0] is an update mask.
                    //
                    //   conf1_r[0] = 1 -> OSR0 <= IMEM[mov_address + 0]
                    //   conf1_r[1] = 1 -> OSR1 <= IMEM[mov_address + 1]
                    //   ...
                    //   conf1_r[7] = 1 -> OSR7 <= IMEM[mov_address + 7]
                    //
                    // This behavior is selected when mov_op_s == 1.
                    // ---------------------------------------------------------------------

                    if (mov_op_s == 1'b1) begin

                        if (conf1_r[0])
                            osr0_r <= mov_data0_s;

                        if (conf1_r[1])
                            osr1_r <= mov_data1_s;

                        if (conf1_r[2])
                            osr2_r <= mov_data2_s;

                        if (conf1_r[3])
                            osr3_r <= mov_data3_s;

                        if (conf1_r[4])
                            osr4_r <= mov_data4_s;

                        if (conf1_r[5])
                            osr5_r <= mov_data5_s;

                        if (conf1_r[6])
                            osr6_r <= mov_data6_s;

                        if (conf1_r[7])
                            osr7_r <= mov_data7_s;

                        update_osr_r <= conf1_r[7:0];

                    end

                    // ---------------------------------------------------------------------
                    // Normal MOV operation.
                    // ---------------------------------------------------------------------
                    else begin

                        case (mov_dest_s)

                            DEST_OSR0: begin
                                osr0_r <= mov_data0_s;
                                update_osr_r[0] <= 1'b1;
                            end

                            DEST_OSR1: begin
                                osr1_r <= mov_data0_s;
                                update_osr_r[1] <= 1'b1;
                            end

                            DEST_OSR2: begin
                                osr2_r <= mov_data0_s;
                                update_osr_r[2] <= 1'b1;
                            end

                            DEST_OSR3: begin
                                osr3_r <= mov_data0_s;
                                update_osr_r[3] <= 1'b1;
                            end

                            DEST_OSR4: begin
                                osr4_r <= mov_data0_s;
                                update_osr_r[4] <= 1'b1;
                            end

                            DEST_OSR5: begin
                                osr5_r <= mov_data0_s;
                                update_osr_r[5] <= 1'b1;
                            end

                            DEST_OSR6: begin
                                osr6_r <= mov_data0_s;
                                update_osr_r[6] <= 1'b1;
                            end

                            DEST_OSR7: begin
                                osr7_r <= mov_data0_s;
                                update_osr_r[7] <= 1'b1;
                            end

                            DEST_CONF0: begin
                                conf0_r <= mov_data0_s[7:0];
                                en_error_injection_o <= mov_data0_s[15];
                            end

                            DEST_CONF1: begin
                                conf1_r <= mov_data0_s;
                            end

                            DEST_CONF_ISRx: begin
                                isr_configs_r[mov_data0_s[9:7]] <= mov_data0_s[6:0];
                                isr_shift_on_mov_r[mov_data0_s[9:7]] <= 1'b1;

                                isr_cpu_clear_r[mov_data0_s[9:7]] <= mov_data0_s[10];
                                isr_cpu_push_r[mov_data0_s[9:7]]  <= mov_data0_s[11];
                            end 

                            DEST_RGP: begin
                                rgp_r <= mov_data0_s;
                            end

                            DEST_MOV_DATA : begin 
                                rd_dmem_req_r <= 1'b1;
                                addr_rd_dmem_r <= mov_slice_s;
                            end

                            DEST_HSPIO: begin 
                                hspio_r <= mov_data0_s[2:0];
                            end 

                            DEST_HSPIO_START: begin 
                                if (transfer_data_out_s == 1'b0) begin
                                    hspio_add_start_r <= mov_data0_s[7:0];
                                end 
                            end 

                            DEST_HSPIO_END: begin 
                                if (transfer_data_out_s == 1'b0) begin
                                    hspio_add_end_r <= mov_data0_s[7:0];
                                end 
                            end

                            // Error injection
                            DEST_AND_MASK: begin
                                and_mask_o <= mov_data0_s[7:0];
                            end

                            DEST_OR_MASK: begin
                                or_mask_o <= mov_data0_s[7:0];
                            end

                            DEST_XOR_MASK: begin
                                xor_mask_o <= mov_data0_s[7:0];
                            end

                            DEST_MASK: begin
                                mask_o <= mov_data0_s[7:0];
                            end

                            DEST_RPC: begin
                                rpc_trigger_o <= mov_data0_s[7:0];
                            end

                            DEST_LEVEL: begin
                                level_o <= mov_data0_s[7:0];
                            end

                            DEST_JITTER: begin
                                jitter_count_o <= mov_data0_s[3:0];
                            end

                            default: begin
                                // Reserved destination.
                            end

                        endcase

                    end

                end


                default: begin
                    // Reserved opcode_s.
                end

            endcase

            // =============================================================
            // Error injection
            // =============================================================

            if (error_inject_valid_i) begin

                case (error_inject_addr_i[4:0])

                    DEST_AND_MASK: begin
                        and_mask_o <= error_inject_data_i[7:0];
                    end

                    DEST_OR_MASK: begin
                        or_mask_o <= error_inject_data_i[7:0];
                    end

                    DEST_XOR_MASK: begin
                        xor_mask_o <= error_inject_data_i[7:0];
                    end

                    DEST_MASK: begin
                        mask_o <= error_inject_data_i[7:0];
                    end

                    DEST_RPC: begin
                        rpc_trigger_o <= error_inject_data_i[7:0];
                    end

                    DEST_LEVEL: begin
                        level_o <= error_inject_data_i[7:0];
                    end

                    DEST_JITTER: begin
                        jitter_count_o <= error_inject_data_i[3:0];
                    end

                    default: begin
                        // Unsupported destination: no update.
                    end

                endcase

            end

        end

    end

    logic [55:0] isr_configs_packed_s;

    always_comb begin
        for (int j = 0; j < 8; j++) begin
            isr_configs_packed_s[j*7 +: 7] = isr_configs_r[j];
        end
    end
    
    PIO uPIO (
        // Clock and reset
        .clk    (clk),
        .rst_ni (boot_reset_ns),

        // Registers
        .update_osr_i (update_osr_r),
        .osr0        (osr0_r),
        .osr1        (osr1_r),
        .osr2        (osr2_r),
        .osr3        (osr3_r),
        .osr4        (osr4_r),
        .osr5        (osr5_r),
        .osr6        (osr6_r),
        .osr7        (osr7_r),

        .isr0        (isr0_s),
        .isr1        (isr1_s),
        .isr2        (isr2_s),
        .isr3        (isr3_s),
        .isr4        (isr4_s),
        .isr5        (isr5_s),
        .isr6        (isr6_s),
        .isr7        (isr7_s),

        .conf0_i            (conf0_r),
        .isr_configs_i      (isr_configs_packed_s),
        .isr_shift_on_mov_i (isr_shift_on_mov_r),
        .isr_cpu_clear_i    (isr_cpu_clear_r),
        .isr_cpu_push_i     (isr_cpu_push_r),

        // I/O
        .gpio_io_2r (gpio_io_2r),
        .gpio_oe    (gpio_oe),
        .gpio_o     (gpio_o),
        .gpio_i     (gpio_i),

        // ISR status
        .isr_full_o (isr_push_o)
    );

    assign transfer_data_out_s = hspio_r[0];
    assign clk_out1_en = hspio_r[1];
    assign clk_out1_pol = hspio_r[2];

    CONTROL_HSPIO u_CONTROL_HSPIO(
    // Clock and reset
    .clk       (clk),
    .rst_ni    (rst_ni),

    // Write interface
    .wr_mem_i     (sram_wr_en_s),
    .wr_byte_en_i (sram_wr_byte_en_s),
    .wr_addr_i    (sram_wr_addr_s),
    .wr_data_i    (sram_wr_data_s),

    // Transfer Enable
    .transfer_data_out_i (transfer_data_out_s),
    .hspio_add_start_i   (hspio_add_start_r),
    .hspio_add_end_i     (hspio_add_end_r),
    // Input interfaces
    .clk_in1    (clk_in1),

    // Output interfaces
    .clk_out1_en     (clk_out1_en),
    .clk_out1_pol    (clk_out1_pol),

    .clk_out1    (hspio_gpio_o[4]),

    // GPIOs
    .gpio_o    (hspio_gpio_o[3:0])
);

endmodule