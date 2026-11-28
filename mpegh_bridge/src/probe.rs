use bridge_api::{RInputTransport, RProbe};

pub fn probe_input(data: &[u8], _transport: RInputTransport, _data_type: u8) -> RProbe {
    if data.len() < 4 {
        return RProbe::pending(0, 4);
    }
    // MHAS sync packet: 0xC0 0x01 0xA5 (or 0xC0 0x01 <sync_len=1> 0xA5)
    // Scan for MHAS sync packet header: packet_type=6 (bits: 00110 -> 0xC0 0x01 ... or sync byte 0xA5).
    // In ISO/IEC 23008-3, MHAS sync packet starts with 0xC0 0x01 0xA5.
    for i in 0..data.len().saturating_sub(2) {
        if data[i] == 0xC0 && data[i + 1] == 0x01 && data[i + 2] == 0xA5 {
            return RProbe::claim(i as u32);
        }
    }
    RProbe::none(data.len().saturating_sub(2) as u32)
}
