//! z-png: Pure-Zig ISO/IEC 15948 PNG decoder and encoder with zero external dependencies.

pub const version = "0.1.0";
pub const abi_version: u32 = 1;

pub const types = @import("types.zig");
pub const crc32 = @import("crc32.zig");
pub const chunk = @import("chunk.zig");
pub const zlib = @import("zlib.zig");
pub const filter = @import("filter.zig");
pub const adam7 = @import("adam7.zig");
pub const decoder = @import("decoder.zig");
pub const encoder = @import("encoder.zig");

pub const Error = types.Error;
pub const ColorType = types.ColorType;
pub const InterlaceMethod = types.InterlaceMethod;
pub const TargetFormat = types.TargetFormat;
pub const CompressionLevel = types.CompressionLevel;
pub const FilterStrategy = types.FilterStrategy;
pub const Header = types.Header;
pub const PhysChunk = types.PhysChunk;
pub const Chromaticities = types.Chromaticities;
pub const Info = types.Info;
pub const DecodeOptions = types.DecodeOptions;
pub const EncodeInput = types.EncodeInput;
pub const EncodeOptions = types.EncodeOptions;
pub const Image = types.Image;

pub const inspect = decoder.inspect;
pub const decode = decoder.decode;
pub const encode = encoder.encode;
