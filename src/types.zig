//! Core PNG data types, error sets, and validation helpers per ISO/IEC 15948.

const std = @import("std");

/// Standard 8-byte PNG file signature (ISO/IEC 15948 §5.2).
pub const png_signature: [8]u8 = .{ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };

/// Maximum dimension allowed by ISO/IEC 15948 (`2^31 - 1`).
pub const max_spec_dimension: u32 = 0x7FFF_FFFF;

pub const Error = error{
    InvalidSignature,
    CorruptChunk,
    CrcMismatch,
    InvalidIhdr,
    MissingPlte,
    InvalidPlte,
    InvalidTrns,
    InvalidChunkOrder,
    DuplicateCriticalChunk,
    UnknownCriticalChunk,
    MissingIdat,
    MissingIend,
    InvalidFilterType,
    ZlibError,
    Adler32Mismatch,
    IncompleteImageData,
    LimitExceeded,
    InvalidArgument,
    OutOfMemory,
};

pub const ColorType = enum(u8) {
    grayscale = 0,
    rgb = 2,
    indexed = 3,
    grayscale_alpha = 4,
    rgba = 6,

    pub fn fromByte(b: u8) ?ColorType {
        return switch (b) {
            0 => .grayscale,
            2 => .rgb,
            3 => .indexed,
            4 => .grayscale_alpha,
            6 => .rgba,
            else => null,
        };
    }

    pub fn channels(self: ColorType) u8 {
        return switch (self) {
            .grayscale => 1,
            .rgb => 3,
            .indexed => 1,
            .grayscale_alpha => 2,
            .rgba => 4,
        };
    }

    pub fn isValidBitDepth(self: ColorType, bit_depth: u8) bool {
        return switch (self) {
            .grayscale => bit_depth == 1 or bit_depth == 2 or bit_depth == 4 or bit_depth == 8 or bit_depth == 16,
            .rgb, .grayscale_alpha, .rgba => bit_depth == 8 or bit_depth == 16,
            .indexed => bit_depth == 1 or bit_depth == 2 or bit_depth == 4 or bit_depth == 8,
        };
    }
};

pub const InterlaceMethod = enum(u8) {
    none = 0,
    adam7 = 1,

    pub fn fromByte(b: u8) ?InterlaceMethod {
        return switch (b) {
            0 => .none,
            1 => .adam7,
            else => null,
        };
    }
};

pub const TargetFormat = enum(u8) {
    /// Preserve the decoded PNG's native color type and bit depth.
    native = 0,
    /// Normalize output to 8-bit RGBA (4 bytes per pixel).
    rgba8 = 1,
    /// Normalize output to 8-bit RGB (3 bytes per pixel).
    rgb8 = 2,
    /// Normalize output to 8-bit Grayscale (1 byte per pixel).
    gray8 = 3,
    /// Normalize output to 8-bit Grayscale + Alpha (2 bytes per pixel).
    gray_alpha8 = 4,

    pub fn fromByte(b: u8) ?TargetFormat {
        return switch (b) {
            0 => .native,
            1 => .rgba8,
            2 => .rgb8,
            3 => .gray8,
            4 => .gray_alpha8,
            else => null,
        };
    }
};

pub const CompressionLevel = enum(u8) {
    none = 0,
    fast = 1,
    default = 2,
    best = 3,

    pub fn fromByte(b: u8) ?CompressionLevel {
        return switch (b) {
            0 => .none,
            1 => .fast,
            2 => .default,
            3 => .best,
            else => null,
        };
    }
};

pub const FilterStrategy = enum(u8) {
    auto = 0,
    none = 1,
    sub = 2,
    up = 3,
    average = 4,
    paeth = 5,

    pub fn fromByte(b: u8) ?FilterStrategy {
        return switch (b) {
            0 => .auto,
            1 => .none,
            2 => .sub,
            3 => .up,
            4 => .average,
            5 => .paeth,
            else => null,
        };
    }
};

pub const Header = struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: ColorType,
    interlace: InterlaceMethod,

    /// Bits per pixel in the raw scanline representation.
    pub fn bitsPerPixel(self: Header) u32 {
        return @as(u32, self.color_type.channels()) * @as(u32, self.bit_depth);
    }

    /// Bytes per pixel used by PNG scanline filters (`max(1, ceil(bpp / 8))`).
    pub fn filterBytesPerPixel(self: Header) usize {
        return @max(@as(usize, 1), (@as(usize, self.bitsPerPixel()) + 7) / 8);
    }

    /// Number of payload bytes in a scanline of `pixel_count` pixels (excluding filter byte).
    pub fn scanlineBytes(self: Header, pixel_count: u32) Error!usize {
        const bits = std.math.mul(u64, @as(u64, pixel_count), @as(u64, self.bitsPerPixel())) catch
            return error.LimitExceeded;
        const bytes = (bits + 7) / 8;
        return std.math.cast(usize, bytes) orelse return error.LimitExceeded;
    }
};

pub const PhysChunk = struct {
    pixels_per_x: u32,
    pixels_per_y: u32,
    unit: u8, // 0 = unknown, 1 = meter
};

pub const Chromaticities = struct {
    white_x: u32,
    white_y: u32,
    red_x: u32,
    red_y: u32,
    green_x: u32,
    green_y: u32,
    blue_x: u32,
    blue_y: u32,
};

pub const TextEntry = struct {
    keyword: []u8,
    text: []u8,

    pub fn deinit(self: *TextEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.keyword);
        allocator.free(self.text);
    }
};

pub const Info = struct {
    header: Header,
    has_trns: bool = false,
    gamma: u32 = 0,
    srgb_intent: ?u8 = null,
    phys: ?PhysChunk = null,
    chrm: ?Chromaticities = null,
};

pub const DecodeOptions = struct {
    target_format: TargetFormat = .rgba8,
    max_width: u32 = 16384,
    max_height: u32 = 16384,
    max_memory_bytes: usize = 256 * 1024 * 1024,
    /// When true, ancillary chunk CRC errors are ignored (strict ISO requires false).
    ignore_ancillary_crc: bool = false,
};

pub const EncodeInput = struct {
    width: u32,
    height: u32,
    color_type: ColorType,
    bit_depth: u8 = 8,
    pixels: []const u8,
};

pub const EncodeOptions = struct {
    compression: CompressionLevel = .default,
    filter: FilterStrategy = .auto,
    interlace: InterlaceMethod = .none,
    /// Optional RGB palette triplets (`palette.len` must be a multiple of 3, 3..768).
    palette: ?[]const u8 = null,
    /// Optional raw `tRNS` payload (alpha table for indexed, 2 bytes for gray, 6 bytes for RGB).
    trns: ?[]const u8 = null,
    /// Optional gamma * 100000 (0 = omit gAMA chunk).
    gamma: u32 = 0,
    /// Optional physical pixel dimensions (`pHYs` chunk).
    phys: ?PhysChunk = null,
};

pub const Image = struct {
    width: u32,
    height: u32,
    color_type: ColorType,
    bit_depth: u8,
    pixels: []u8,
    info: Info,
    /// Present when `target_format == .native` and the PNG had a `PLTE` chunk (RGB triplets).
    palette: ?[]u8 = null,
    /// Present when `target_format == .native` and the PNG had a `tRNS` chunk.
    trns: ?[]u8 = null,

    pub fn deinit(self: *Image, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        if (self.palette) |p| allocator.free(p);
        if (self.trns) |t| allocator.free(t);
        self.* = undefined;
    }
};
