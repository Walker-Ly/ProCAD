//! ProCore. A model is an immutable solid definition, never its tessellation.
pub mod datum;
pub mod profile;

use std::fmt;

/// A rejected operation has no output body. The optional node is an input index.
#[derive(Debug, Clone, PartialEq)]
pub struct Error {
    pub message: &'static str,
    pub node: Option<usize>,
}
impl Error {
    pub const fn new(message: &'static str) -> Self {
        Self {
            message,
            node: None,
        }
    }
    pub fn at(mut self, node: usize) -> Self {
        self.node.get_or_insert(node);
        self
    }
}
impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if let Some(i) = self.node {
            write!(f, "Feature {}. ", i + 1)?;
        }
        f.write_str(self.message)
    }
}
impl std::error::Error for Error {}
pub type Result<T> = std::result::Result<T, Error>;

fn require(ok: bool, message: &'static str) -> Result<()> {
    if ok { Ok(()) } else { Err(Error::new(message)) }
}

pub mod blend;
pub mod boundary;
mod bridge;
pub mod coordination;
mod crossing;
pub mod exchange;
pub mod facet;
pub mod forge;
pub mod gauge;
pub mod grade;
mod lathe;
mod ortho;
mod polyclip;
mod port;
pub mod orthographic;
pub mod prism;
pub mod relay;
pub mod rigid;
pub mod rooms;
pub mod scan;
mod shells;
pub mod spatial;
pub mod spline;
mod strata;
mod trim;
