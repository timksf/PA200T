package TestsMainTest;
    import StmtFSM :: *;
    import GetPut :: *;
    import Connectable :: *;

    import BlueAXI :: *;
    import Axi4Lite :: *;
    import Mdio :: *;
    import MdioCsr :: *;
    import EthernetTypes :: *;
    import UdpRgmiiCsr :: *;
    import UdpTraffic :: *;

    import TestHelper :: *;
    import PA200T_BUS :: *;
    import PA200T_UART :: *;

    // Bus test: JTAG-side AXI4-Lite master -> address map -> UART + MDIO.
    // A small RTL8211F model answers Clause 22 reads at PHY address 1.
    (* synthesize *)
    module [Module] mkTestsMainTest(TestHelper::TestHandler);

        PA200T_UART_ifc i_uart <- mkPA200T_UART;
        MdioAxiLite_ifc i_mdio <- mkMdioAxiLite;

        // ETH needs the RGMII MAC (Verilog only), so it is left out like a NO_UDP build, and so is the camera.
        // The traffic block is pure BSV; its streams loop back onto themselves.
        Axi4LiteSlaveFab_ifc#(32, 32) i_eth     <- mkPA200T_ErrorSlave;
        Axi4LiteSlaveFab_ifc#(32, 32) i_cam     <- mkPA200T_ErrorSlave;
        UdpTrafficAxiLite_ifc i_traffic <- mkUdpTrafficAxiLite;

        mkConnection(i_traffic.tx_payload, i_traffic.rx_payload);
        rule r_traffic_loop;
            let req <- i_traffic.tx_header.get;
            UdpRxHeader hdr = unpack(0);
            hdr.length = req.payload_length + 8;
            i_traffic.rx_header.put(hdr);
        endrule

        Axi4LiteSlaveFab_ifc#(32, 32) i_bus <- mkPA200T_Bus(
            axi4_lite_slave_fab(i_uart.s_rd, i_uart.s_wr),
            axi4_lite_slave_fab(i_mdio.s_rd, i_mdio.s_wr),
            i_eth,
            axi4_lite_slave_fab(i_traffic.s_rd, i_traffic.s_wr),
            i_cam
        );

        AXI4_Lite_Master_Rd#(32, 32) i_rd <- mkAXI4_Lite_Master_Rd(2);
        AXI4_Lite_Master_Wr#(32, 32) i_wr <- mkAXI4_Lite_Master_Wr(2);
        mkConnection(axi4_lite_master_fab(i_rd.fab, i_wr.fab), i_bus);

        rule r_uart_idle;
            i_uart.rx(1);
        endrule

        // ---- PHY model -------------------------------------------------
        Reg#(Bit#(1))  rg_mdc     <- mkReg(0);
        Reg#(Bit#(6))  rg_rises   <- mkReg(0);
        Reg#(Bit#(6))  rg_falls   <- mkReg(0);
        Reg#(Bit#(14)) rg_header  <- mkReg(0);
        Reg#(Bool)     rg_respond <- mkReg(False);
        Reg#(Bit#(16)) rg_answer  <- mkReg('1);

        function Bit#(16) phy_reg(Bit#(5) r);
            return case(r)
                2:       16'h001C; // PHYID1
                3:       16'hC916; // PHYID2
                default: 16'h0000;
            endcase;
        endfunction

        rule r_phy_edges;
            let mdc = i_mdio.pins.mdc;
            rg_mdc <= mdc;
            if(mdc == 1 && rg_mdc == 0) begin
                rg_rises  <= rg_rises + 1;
                rg_header <= {rg_header[12:0], i_mdio.pins.mdio_o};
            end
            if(mdc == 0 && rg_mdc == 1) begin
                rg_falls <= rg_falls + 1;
                // ST, OP, PHYAD, REGAD are complete after 46 rising edges.
                if(rg_falls == 45) begin
                    Bit#(2) st  = rg_header[13:12];
                    Bit#(2) op  = rg_header[11:10];
                    Bit#(5) phy = rg_header[9:5];
                    Bit#(5) r   = rg_header[4:0];
                    rg_respond <= st == 2'b01 && op == 2'b10 && phy == 1;
                    rg_answer  <= phy_reg(r);
                end
            end
        endrule

        rule r_phy_drive;
            Bit#(1) value = 1; // external pull-up
            if(rg_respond && i_mdio.pins.mdc == 1) begin
                if(rg_falls == 46) value = 0;
                else if(rg_falls >= 47 && rg_falls <= 62) value = rg_answer[62 - rg_falls];
            end
            if(i_mdio.pins.mdio_oe) value = i_mdio.pins.mdio_o;
            i_mdio.pins.mdio_i(value);
        endrule

        // ---- bus helpers -----------------------------------------------
        Reg#(Bit#(32)) rg_data   <- mkReg(0);
        Reg#(UInt#(32)) rg_cycle <- mkReg(0);
        Reg#(UInt#(32)) rg_errors <- mkReg(0);

        rule r_timeout;
            rg_cycle <= rg_cycle + 1;
            if(rg_cycle == 200000) begin
                $display("ERROR: test timeout");
                $finish(1);
            end
        endrule

        function Stmt rd_q(Bit#(32) addr, AXI4_Lite_Response exp_resp, Maybe#(Bit#(32)) exp_data, Bool quiet);
            return seq
                axi4_lite_read(i_rd, addr);
                action
                    let r <- i_rd.response.get;
                    rg_data <= r.data;
                    Bool ok = r.resp == exp_resp;
                    if(exp_data matches tagged Valid .d &&& r.resp == OKAY) ok = ok && r.data == d;
                    if(!ok) begin
                        $display("ERROR: read  0x%08h -> 0x%08h ", addr, r.data, fshow(r.resp));
                        rg_errors <= rg_errors + 1;
                    end else if(!quiet)
                        $display("read  0x%08h -> 0x%08h ", addr, r.data, fshow(r.resp));
                endaction
            endseq;
        endfunction

        function Stmt rd(Bit#(32) addr, AXI4_Lite_Response exp_resp, Maybe#(Bit#(32)) exp_data) =
            rd_q(addr, exp_resp, exp_data, False);

        function Stmt wr(Bit#(32) addr, Bit#(32) data, AXI4_Lite_Response exp_resp);
            return seq
                axi4_lite_write(i_wr, addr, data);
                action
                    let r <- i_wr.response.get;
                    if(r.resp != exp_resp) begin
                        $display("ERROR: write 0x%08h <- 0x%08h ", addr, data, fshow(r.resp));
                        rg_errors <= rg_errors + 1;
                    end else
                        $display("write 0x%08h <- 0x%08h ", addr, data, fshow(r.resp));
                endaction
            endseq;
        endfunction

        Bit#(32) mdio = 'h1000;

        // Clause 22 read; leaves STATUS in rg_data, READ_DATA checked separately.
        function Stmt mdio_read(Bit#(5) phy, Bit#(5) r, Bit#(32) exp_status, Maybe#(Bit#(32)) exp_data);
            return seq
                wr(mdio + 'h0c, 6, OKAY);
                wr(mdio + 'h00, zeroExtend({phy, 3'b000, r}), OKAY);
                wr(mdio + 'h08, 1, OKAY);
                rg_data <= 1;
                while((rg_data & 1) != 0)
                    rd_q(mdio + 'h0c, OKAY, tagged Invalid, True);
                rd(mdio + 'h0c, OKAY, tagged Valid exp_status);
                rd(mdio + 'h10, OKAY, exp_data);
            endseq;
        endfunction

        Stmt s = seq
            // address decode and local offsets
            rd('h0000_0000, OKAY,   tagged Valid 'h0001_000D); // UART MIV
            wr('h0000_0008, 'h1234, OKAY);                      // UART BAUD
            rd('h0000_0008, OKAY,   tagged Valid 'h1234);
            rd(mdio + 'h14, OKAY,   tagged Valid 64);           // MDIO DIVIDER reset
            wr(mdio + 'h14, 8,      OKAY);
            rd(mdio + 'h14, OKAY,   tagged Valid 8);
            rd('h0000_0008, OKAY,   tagged Valid 'h1234);       // no aliasing
            rd('h0000_2000, DECERR, tagged Invalid);            // ETH not built
            rd('h0000_4000, DECERR, tagged Invalid);            // CAM not built
            rd('h0000_3000, OKAY,   tagged Valid 'h00010000);   // traffic VERSION, local offset 0
            rd('h0000_3010, OKAY,   tagged Valid 1472);         // TX_LENGTH default
            wr('h8000_1014, 0,      DECERR);                    // unmapped, high bits
            rd(mdio + 'h100, DECERR, tagged Invalid);           // hole inside MDIO

            // PHY ID read at address 1
            wr(mdio + 'h18, 1, OKAY);                           // release PHY reset
            mdio_read(1, 2, 2, tagged Valid 'h001C);
            mdio_read(1, 3, 2, tagged Valid 'hC916);
            // absent PHY: NO_ACK, bus reads ones
            mdio_read(5, 2, 6, tagged Valid 'hFFFF);

            if(rg_errors == 0) $display("PASS: PA200T bus and MDIO PHY ID");
            else $display("ERROR: %0d failures", rg_errors);
        endseq;
        FSM testFSM <- mkFSM(s);

        method Action go();
            testFSM.start();
        endmethod

        method Bool done();
            return testFSM.done();
        endmethod
    endmodule

endpackage
