// The record that shipped as Yuyue.Core.TimeSpan and shadowed System.TimeSpan.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct TimeSpan {
    pub t0: f64,
    pub t1: f64,
}
