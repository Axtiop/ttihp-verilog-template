module FSM #(
    parameter int unsigned NumGPIOS = 8,
    parameter int unsigned IMEM_DEPTH = 256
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
    input logic [7:0]  data_out,
    input logic        data_valid,

    // Boot status
    input logic        boot_finished,

    // Number of received words, saturating at 512
    input logic [8:0]  word_count,
    input logic        imem_load,
    input logic        dmem_load,

    output logic [127:0] isr_regs,
    output logic [7:0]   isr_push,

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
    logic boot_reset_n;
    assign boot_reset_n = rst_ni & boot_finished;  

    // resynchronised I/Os to avoid metastability
    logic [NumGPIOS-1:0] gpio_io_2r;


    // =========================================================================
    // Types / constants
    // =========================================================================

    localparam int unsigned ADDR_WIDTH = 8;
    localparam int unsigned DATA_WIDTH = 16;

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

    logic [7:0] pc;

    // OSR
    logic [15:0] osr0;
    logic [15:0] osr1;
    logic [15:0] osr2;
    logic [15:0] osr3;
    logic [15:0] osr4;
    logic [15:0] osr5;
    logic [15:0] osr6;
    logic [15:0] osr7;
    logic [7:0] update_osr;

    // ISR
    logic [15:0] isr0;
    logic [15:0] isr1;
    logic [15:0] isr2;
    logic [15:0] isr3;
    logic [15:0] isr4;
    logic [15:0] isr5;
    logic [15:0] isr6;
    logic [15:0] isr7;
    
    assign isr_regs = {isr7, isr6, isr5, isr4, isr3, isr2, isr1, isr0};

    logic [7:0] isr_cpu_clear;
    logic [7:0] isr_cpu_push;

    // Other registers
    logic [7:0]  conf0;
    logic [15:0] conf1;
    logic [15:0] rgp;

    // 8 ISR configurations, indexed by ISR ID [6:4]
    logic [6:0] isr_configs [0:7];

    // =========================================================================
    // Instruction memory
    // =========================================================================
logic [127:0] dmem;

logic [15:0] instruction;

logic        imem_wr_en;
logic        imem_wr_byte_en;
logic [7:0]  imem_wr_addr;
logic [7:0]  imem_wr_data;

logic        imem_rd_en;
logic [7:0]  imem_rd_addr;

logic [15:0] imem_rdata;

logic        dmem_wr_en;
logic        dmem_wr_byte_en;
logic [7:0]  dmem_wr_addr;
logic [7:0]  dmem_wr_data;

logic        dmem_rd_en;
logic [7:0]  dmem_rd_addr;

logic [15:0] dmem_rdata;


// ------------------------------------------------------------
// IMEM write interface
// ------------------------------------------------------------

assign imem_wr_en      = !boot_finished && data_valid && imem_load;
assign imem_wr_byte_en = word_count[0];
assign imem_wr_addr    = word_count[8:1];
assign imem_wr_data    = data_out;

assign dmem_wr_en      = !boot_finished && data_valid && !imem_load && dmem_load;
assign dmem_wr_byte_en = word_count[0];
assign dmem_wr_addr    = word_count[8:1];
assign dmem_wr_data    = data_out;


// -----------------------------------------------------------
// HSPIO write interface 
// -----------------------------------------------------------
logic sram_wr_en;
logic sram_wr_byte_en;
logic [7:0] sram_wr_addr;
logic [7:0] sram_wr_data;

assign sram_wr_en      = !boot_finished && data_valid && !imem_load && !dmem_load;
assign sram_wr_byte_en = word_count[0];
assign sram_wr_addr    = word_count[8:1];
assign sram_wr_data    = data_out;

// ------------------------------------------------------------
// IMEM read interface
// ------------------------------------------------------------

assign imem_rd_en   = boot_finished;
assign imem_rd_addr = pc;
assign current_rpc_o = pc;

assign instruction = imem_rdata;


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
    .wr_en      (imem_wr_en),
    .wr_byte_en (imem_wr_byte_en),
    .wr_addr    (imem_wr_addr),
    .wr_data    (imem_wr_data),

    // Read
    .rd_en      (imem_rd_en),
    .rd_addr    (imem_rd_addr),
    .rd_data    (imem_rdata)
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
    .wr_en      (dmem_wr_en),
    .wr_byte_en (dmem_wr_byte_en),
    .wr_addr    (dmem_wr_addr),
    .wr_data    (dmem_wr_data),

    // Read
    .rd_en      (dmem_rd_en),
    .rd_addr    (dmem_rd_addr),
    .rd_data    (dmem_rdata)
);

// ------------------------------------------------------------
// MOV slice loader: reads dmem_ram 16 bits at a time into dmem[127:0]
// ------------------------------------------------------------
// ------------------------------------------------------------
// MOV slice loader: reads dmem_ram 16 bits at a time into dmem[127:0]
// ------------------------------------------------------------
logic [4:0] addr_rd_dmem;  // slice address, valid with rd_dmem_req
logic       rd_dmem_req;   // one-cycle pulse: start a new slice read

logic [2:0] rd_cnt;        // next word index to request (after the first)
logic [4:0] slice_q;       // latched slice address
logic       mov_issue;     // still issuing reads
logic       rd_vld;        // dmem_rdata valid this cycle (1-cycle RAM latency)
logic [2:0] rd_idx_d;      // word index of the data arriving

wire mov_busy  = mov_issue || rd_vld;
wire mov_start = rd_dmem_req && !mov_busy;   // request while busy is ignored

// RAM read port, driven only by this loader
assign dmem_rd_en   = mov_start || mov_issue;
assign dmem_rd_addr = mov_start ? {addr_rd_dmem, 3'd0}
                                : {slice_q,      rd_cnt};

always_ff @(posedge clk or negedge rst_ni) begin
    if (!rst_ni) begin
        dmem      <= '0;
        rd_cnt    <= '0;
        slice_q   <= '0;
        mov_issue <= 1'b0;
        rd_vld    <= 1'b0;
        rd_idx_d  <= '0;
    end
    else if (boot_finished) begin
        // Match the RAM's one-cycle read latency
        rd_vld   <= dmem_rd_en;
        rd_idx_d <= mov_start ? 3'd0 : rd_cnt;

        // Store the word that arrives this cycle
        if (rd_vld)
            dmem[16*rd_idx_d +: 16] <= dmem_rdata;

        if (mov_start) begin
            slice_q   <= addr_rd_dmem;
            rd_cnt    <= 3'd1;        // word 0 is read this cycle
            mov_issue <= 1'b1;
        end
        else if (mov_issue) begin
            rd_cnt <= rd_cnt + 3'd1;
            if (rd_cnt == 3'd7)
                mov_issue <= 1'b0;
        end
    end
end

    // =========================================================================
    // Instruction decode
    // =========================================================================

    logic [1:0] opcode;
    logic wait_active;
    logic jump_active;
    assign opcode = jump_active ? OP_NOP :
                    wait_active ? OP_WAIT :
                    instruction[15:14];


    // -------------------------------------------------------------------------
    // JMP fields
    //
    // 15:14 = opcode
    // 13:12 = RES
    // 11:8  = COND
    // 7:0   = Address
    // -------------------------------------------------------------------------

    logic [2:0]  jmp_cond;
    logic [7:0]  jmp_address;

    assign jmp_cond    = instruction[10:8];
    assign jmp_address = instruction[7:0];


    // -------------------------------------------------------------------------
    // WAIT fields
    //
    // 15:14 = opcode
    // 13:11 = RES
    // 10    = Pol
    // 9:8   = src
    // 7:0   = Imm
    // -------------------------------------------------------------------------

    logic       wait_pol;
    logic [1:0] wait_src;
    logic [7:0] wait_imm;
    logic       wait_pol_r;
    logic [1:0] wait_src_r;
    logic [7:0] wait_imm_r;
    logic [7:0] wait_count;

    assign wait_pol = wait_active ? wait_pol_r : instruction[10];
    assign wait_src = wait_active ? wait_src_r : instruction[9:8];
    assign wait_imm = wait_active ? wait_imm_r : instruction[7:0];

    // -------------------------------------------------------------------------
    // MOV fields
    //
    // 15:14 = opcode
    // 13    = Imm
    // 12:10 = Op
    // 9:7   = Dest
    // 6:0   = src/Imm
    // -------------------------------------------------------------------------

    logic       mov_op;
    logic [4:0] mov_dest;
    logic [4:0] mov_slice;
    logic [2:0] mov_word;
    logic [7:0] isr_shift_on_mov;

    assign mov_op      = instruction[13];
    assign mov_dest    = instruction[12:8];
    assign mov_slice   = instruction[4:0];
    assign mov_word  = mov_op ? 3'b000 : instruction[7:5];
    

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

    logic [15:0] mov_data0;
    logic [15:0] mov_data1;
    logic [15:0] mov_data2;
    logic [15:0] mov_data3;
    logic [15:0] mov_data4;
    logic [15:0] mov_data5;
    logic [15:0] mov_data6;
    logic [15:0] mov_data7;


    assign mov_data0 = dmem[mov_word*16 +:16];
    assign mov_data1 = dmem[31:16];
    assign mov_data2 = dmem[47:32];
    assign mov_data3 = dmem[63:48];
    assign mov_data4 = dmem[79:64];
    assign mov_data5 = dmem[95:80];
    assign mov_data6 = dmem[111:96];
    assign mov_data7 = dmem[127:112];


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

    localparam logic [4:0] DEST_ISR0  = 5'd8;
    localparam logic [4:0] DEST_ISR1  = 5'd9;
    localparam logic [4:0] DEST_ISR2  = 5'd10;
    localparam logic [4:0] DEST_ISR3  = 5'd11;
    localparam logic [4:0] DEST_ISR4  = 5'd12;
    localparam logic [4:0] DEST_ISR5  = 5'd13;
    localparam logic [4:0] DEST_ISR6  = 5'd14;
    localparam logic [4:0] DEST_ISR7  = 5'd15;
    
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

    logic [2:0] hspio_reg;
    logic [7:0] hspio_add_start;
    logic [7:0] hspio_add_end;
    logic transfer_data_out;
    logic clk_out1_en;
    logic clk_out1_pol;


    // =========================================================================
    // Sequential CPU
    // =========================================================================

    always_ff @(posedge clk or negedge boot_reset_n) begin

        if (!boot_reset_n) begin

            pc         <= 8'h00;
            wait_active <= 1'b0;
            jump_active <= 1'b0;
            update_osr <= 8'h00;

            osr0   <= 16'h0000;
            osr1   <= 16'h0000;
            osr2   <= 16'h0000;
            osr3   <= 16'h0000;
            osr4   <= 16'h0000;
            osr5   <= 16'h0000;
            osr6   <= 16'h0000;
            osr7   <= 16'h0000;

            conf0       <= 8'hff;
            conf1       <= 16'h0000;
            for (int i = 0; i < 8; i++) begin
                isr_configs[i] <= '0;
            end
            rgp         <= 16'h0000;
            wait_count  <= 8'h00;
            isr_shift_on_mov <= 8'h00;

            hspio_add_start <= 8'h00;
            hspio_add_end <= 8'h00;
            hspio_reg <= 3'd0;

            isr_cpu_clear <= 8'h00;
            isr_cpu_push  <= 8'h00;

            and_mask_o  <= 8'hFF;
            or_mask_o   <= 8'h00;
            xor_mask_o  <= 8'h00;
            mask_o      <= 8'h00;
            rpc_trigger_o  <= 8'h00;
            level_o        <= 8'h00;
            jitter_count_o <= 4'h0;
            en_error_injection_o <= 1'b0;

            rd_dmem_req <= 1'b0;
            addr_rd_dmem <= 5'b00000;


        end
        else begin

            // Default: next instruction
            pc <= pc + 8'd1;
            update_osr <= 8'h00;
            isr_shift_on_mov <= 8'h00;
            jump_active <= 1'b0;
            if (wait_active) begin
                wait_pol_r <= wait_pol_r;
                wait_src_r <= wait_src_r;
                wait_imm_r <= wait_imm_r;
            end 
            else begin
                wait_pol_r <= wait_pol;
                wait_src_r <= wait_src;
                wait_imm_r <= wait_imm;
            end

            isr_cpu_clear    <= 8'h00; // One cycle long
            isr_cpu_push     <= 8'h00; // One cycle long

            rd_dmem_req <= 1'b0;
            case (opcode)

                // =============================================================
                // JMP
                // =============================================================

                OP_JMP: begin

                    case (jmp_cond)

                        // -------------------------------------------------------------
                        // 000: Unconditional jump
                        // -------------------------------------------------------------

                        3'b000: begin
                            pc <= jmp_address;
                            jump_active <= 1'b1;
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
                            if (rgp != 16'h0000) begin
                                rgp <= rgp - 16'd1;
                                pc  <= jmp_address;
                                jump_active <= 1'b1;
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

                    case (wait_src)

                        
                        2'b00: begin

                            wait_active <= 1'b1;
                            // Wait/count mode
                            if (wait_count < wait_imm) begin
                                wait_count <= wait_count + 8'd1;
                                pc         <= pc;
                                wait_active <= 1'b1;
                            end
                            else begin
                                wait_count <= 8'h00;
                                wait_active <= 1'b0;
                                // pc already incremented above
                            end
                        end

                        2'b01: begin
                            // GPIO wait
                            //
                            // wait_imm = GPIO mask
                            // wait_pol = expected GPIO level
                            //
                            // For every bit where wait_imm == 1:
                            //     if GPIO == wait_pol
                            //         condition is satisfied -> leave WAIT
                            //
                            // If none of the selected GPIOs match:
                            //     stay on the WAIT instruction.

                            if (|(wait_imm & gpio_io_2r) && !wait_pol) begin
                                // At least one selected GPIO is 1.
                                // wait_pol == 0, so this isn't a match.
                                wait_active <= 1'b1;
                                pc <= pc;
                            end
                            else if (|((~wait_imm) & gpio_io_2r) && wait_pol) begin
                                // This isn't the desired masked comparison.
                                wait_active <= 1'b1;
                                pc <= pc;
                            end
                            else begin
                                wait_active <= 1'b0;
                            end

                        end

                        default: begin
                            // Other WAIT sources not implemented yet.
                            pc <= pc;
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
                    // conf1[7:0] is an update mask.
                    //
                    //   conf1[0] = 1 -> OSR0 <= IMEM[mov_address + 0]
                    //   conf1[1] = 1 -> OSR1 <= IMEM[mov_address + 1]
                    //   ...
                    //   conf1[7] = 1 -> OSR7 <= IMEM[mov_address + 7]
                    //
                    // This behavior is selected when mov_op == 1.
                    // ---------------------------------------------------------------------

                    if (mov_op == 1'b1) begin

                        if (conf1[0])
                            osr0 <= mov_data0;

                        if (conf1[1])
                            osr1 <= mov_data1;

                        if (conf1[2])
                            osr2 <= mov_data2;

                        if (conf1[3])
                            osr3 <= mov_data3;

                        if (conf1[4])
                            osr4 <= mov_data4;

                        if (conf1[5])
                            osr5 <= mov_data5;

                        if (conf1[6])
                            osr6 <= mov_data6;

                        if (conf1[7])
                            osr7 <= mov_data7;

                        update_osr <= conf1[7:0];

                    end

                    // ---------------------------------------------------------------------
                    // Normal MOV operation.
                    // ---------------------------------------------------------------------
                    else begin

                        case (mov_dest)

                            DEST_OSR0: begin
                                osr0 <= mov_data0;
                                update_osr[0] <= 1'b1;
                            end

                            DEST_OSR1: begin
                                osr1 <= mov_data0;
                                update_osr[1] <= 1'b1;
                            end

                            DEST_OSR2: begin
                                osr2 <= mov_data0;
                                update_osr[2] <= 1'b1;
                            end

                            DEST_OSR3: begin
                                osr3 <= mov_data0;
                                update_osr[3] <= 1'b1;
                            end

                            DEST_OSR4: begin
                                osr4 <= mov_data0;
                                update_osr[4] <= 1'b1;
                            end

                            DEST_OSR5: begin
                                osr5 <= mov_data0;
                                update_osr[5] <= 1'b1;
                            end

                            DEST_OSR6: begin
                                osr6 <= mov_data0;
                                update_osr[6] <= 1'b1;
                            end

                            DEST_OSR7: begin
                                osr7 <= mov_data0;
                                update_osr[7] <= 1'b1;
                            end

                            DEST_CONF0: begin
                                conf0 <= mov_data0[7:0];
                                en_error_injection_o <= mov_data0[15];
                            end

                            DEST_CONF1: begin
                                conf1 <= mov_data0;
                            end

                            DEST_CONF_ISRx: begin
                                isr_configs[mov_data0[9:7]] <= mov_data0[6:0];
                                isr_shift_on_mov[mov_data0[9:7]] <= 1'b1;

                                isr_cpu_clear[mov_data0[9:7]] <= mov_data0[10];
                                isr_cpu_push[mov_data0[9:7]]  <= mov_data0[11];
                            end 

                            DEST_RGP: begin
                                rgp <= mov_data0;
                            end

                            DEST_MOV_DATA : begin 
                                rd_dmem_req <= 1'b1;
                                addr_rd_dmem <= mov_data0[4:0];
                            end

                            DEST_HSPIO: begin 
                                hspio_reg <= mov_data0[2:0];
                            end 

                            DEST_HSPIO_START: begin 
                                if (transfer_data_out == 1'b0) begin
                                    hspio_add_start <= mov_data0[7:0];
                                end 
                            end 

                            DEST_HSPIO_END: begin 
                                if (transfer_data_out == 1'b0) begin
                                    hspio_add_end <= mov_data0[7:0];
                                end 
                            end

                            // Error injection
                            DEST_AND_MASK: begin
                                and_mask_o <= mov_data0[7:0];
                            end

                            DEST_OR_MASK: begin
                                or_mask_o <= mov_data0[7:0];
                            end

                            DEST_XOR_MASK: begin
                                xor_mask_o <= mov_data0[7:0];
                            end

                            DEST_MASK: begin
                                mask_o <= mov_data0[7:0];
                            end

                            DEST_RPC: begin
                                rpc_trigger_o <= mov_data0[7:0];
                            end

                            DEST_LEVEL: begin
                                level_o <= mov_data0[7:0];
                            end

                            DEST_JITTER: begin
                                jitter_count_o <= mov_data0[3:0];
                            end

                            default: begin
                                // Reserved destination.
                            end

                        endcase

                    end

                end


                default: begin
                    // Reserved opcode.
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

    logic [55:0] isr_configs_packed;

    always_comb begin
        for (int j = 0; j < 8; j++) begin
            isr_configs_packed[j*7 +: 7] = isr_configs[j];
        end
    end
    
    PIO uPIO (
        // Clock and reset
        .clk    (clk),
        .rst_ni (boot_reset_n),

        // Registers
        .update_osr (update_osr),
        .osr0        (osr0),
        .osr1        (osr1),
        .osr2        (osr2),
        .osr3        (osr3),
        .osr4        (osr4),
        .osr5        (osr5),
        .osr6        (osr6),
        .osr7        (osr7),

        .isr0        (isr0),
        .isr1        (isr1),
        .isr2        (isr2),
        .isr3        (isr3),
        .isr4        (isr4),
        .isr5        (isr5),
        .isr6        (isr6),
        .isr7        (isr7),

        .conf0      (conf0),
        .isr_configs (isr_configs_packed),
        .isr_shift_on_mov (isr_shift_on_mov),
        .isr_cpu_clear (isr_cpu_clear),
        .isr_cpu_push  (isr_cpu_push),

        // I/O
        .gpio_io_2r (gpio_io_2r),
        .gpio_oe    (gpio_oe),
        .gpio_o     (gpio_o),
        .gpio_i     (gpio_i),

        // ISR status
        .isr_full   (isr_push)
    );

    assign transfer_data_out = hspio_reg[0];
    assign clk_out1_en = hspio_reg[1];
    assign clk_out1_pol = hspio_reg[2];

    CONTROL_HSPIO u_CONTROL_HSPIO(
    // Clock and reset
    .clk       (clk),
    .rst_ni    (rst_ni),

    // Write interface
    .wr_mem_i     (sram_wr_en),
    .wr_byte_en_i (sram_wr_byte_en),
    .wr_addr_i    (sram_wr_addr),
    .wr_data_i    (sram_wr_data),

    // Transfer Enable
    .transfer_data_out (transfer_data_out),
    .hspio_add_start (hspio_add_start),
    .hspio_add_end   (hspio_add_end),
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