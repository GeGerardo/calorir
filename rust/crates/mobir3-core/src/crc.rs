const CRC32_TABLE: [u32; 256] = {
    let mut table = [0; 256];
    let mut index = 0;
    while index < table.len() {
        let mut crc = index as u32;
        let mut bit = 0;
        while bit < 8 {
            crc = if crc & 1 == 0 {
                crc >> 1
            } else {
                (crc >> 1) ^ 0xEDB8_8320
            };
            bit += 1;
        }
        table[index] = crc;
        index += 1;
    }
    table
};

/// Reflected IEEE CRC-32 with an initial value and final XOR of zero.
pub fn guide_crc32(bytes: &[u8]) -> u32 {
    bytes.iter().fold(0, |crc, &byte| {
        CRC32_TABLE[((crc as u8) ^ byte) as usize] ^ (crc >> 8)
    })
}
