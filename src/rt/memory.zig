//! Translate runtime addresses (offsets in "linear memory", one region that
//! the host reserves, see vmhost.zig) to host addresses.

pub var base: usize = 0;
pub var size: usize = 0;

pub inline fn ptr(addr: usize) [*]u8 {
    return @ptrFromInt(base + addr);
}

pub inline fn constPtr(addr: usize) [*]const u8 {
    return @ptrFromInt(base + addr);
}

pub inline fn offset(addr: usize) usize {
    return addr - base;
}
