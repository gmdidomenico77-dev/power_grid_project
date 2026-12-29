//Counts clock cycles across lr_consensus
//both AXI-stream links pass straight through this module as wires, so it adds no latency and changes no data
//the count starts on the cycle the first input word is accepted and stops on the cycle the output word (TLAST) is accepted, counting both ends
//the last finished measurement is held on count and read through AXI GPIO

module stream_timer (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis_in:m_axis_in:s_axis_out:m_axis_out, ASSOCIATED_RESET aresetn" *)
    input  wire        aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        aresetn,

    // DMA MM2S into the timer
    input  wire [31:0] s_axis_in_tdata,
    input  wire [3:0]  s_axis_in_tkeep,
    input  wire        s_axis_in_tlast,
    input  wire        s_axis_in_tvalid,
    output wire        s_axis_in_tready,
    // timer into lr_consensus in_r
    output wire [31:0] m_axis_in_tdata,
    output wire [3:0]  m_axis_in_tkeep,
    output wire        m_axis_in_tlast,
    output wire        m_axis_in_tvalid,
    input  wire        m_axis_in_tready,
    // lr_consensus out_r into the timer
    input  wire [31:0] s_axis_out_tdata,
    input  wire [3:0]  s_axis_out_tkeep,
    input  wire        s_axis_out_tlast,
    input  wire        s_axis_out_tvalid,
    output wire        s_axis_out_tready,
    // timer into DMA S2MM
    output wire [31:0] m_axis_out_tdata,
    output wire [3:0]  m_axis_out_tkeep,
    output wire        m_axis_out_tlast,
    output wire        m_axis_out_tvalid,
    input  wire        m_axis_out_tready,

    output reg  [31:0] count
);
    // pass-through, nothing registered
    assign m_axis_in_tdata   = s_axis_in_tdata;
    assign m_axis_in_tkeep   = s_axis_in_tkeep;
    assign m_axis_in_tlast   = s_axis_in_tlast;
    assign m_axis_in_tvalid  = s_axis_in_tvalid;
    assign s_axis_in_tready  = m_axis_in_tready;

    assign m_axis_out_tdata  = s_axis_out_tdata;
    assign m_axis_out_tkeep  = s_axis_out_tkeep;
    assign m_axis_out_tlast  = s_axis_out_tlast;
    assign m_axis_out_tvalid = s_axis_out_tvalid;
    assign s_axis_out_tready = m_axis_out_tready;

    // a word moves when valid and ready are both high on the same clock
    wire first_in = s_axis_in_tvalid  & m_axis_in_tready;
    wire last_out = s_axis_out_tvalid & m_axis_out_tready & s_axis_out_tlast;

    reg        running;
    reg [31:0] cycles;

    always @(posedge aclk) begin
        if (!aresetn) begin
            running <= 1'b0;
            cycles  <= 32'd0;
            count   <= 32'd0;
        end else if (!running) begin
            if (first_in) begin
                running <= 1'b1;
                cycles  <= 32'd1;
            end
        end else begin
            cycles <= cycles + 32'd1;
            if (last_out) begin
                running <= 1'b0;
                count   <= cycles + 32'd1;
            end
        end
    end
endmodule