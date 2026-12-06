//! `--trace`: every report to and from the stick, as hex lines.

use std::io;
use std::io::Write;
use std::time::Duration;
use std::time::Instant;

use temper_hid::protocol::Report;
use temper_hid::protocol::Transport;

/// A transport that passes everything to `transport` and, when it has a
/// `sink`, writes a line there per report sent or received and per
/// receive that times out.  Each line starts with the seconds since the
/// trace began, so the gaps between reports can be read off.
#[derive(Debug)]
pub(crate) struct Trace<T, W> {
    /// The transport traced.
    transport: T,
    /// Where lines go; `None` traces nothing.
    sink: Option<W>,
    /// When the trace began.
    start: Instant,
}

impl<T, W> Trace<T, W> {
    pub(crate) fn new(transport: T, sink: Option<W>) -> Self {
        Self {
            transport,
            sink,
            start: Instant::now(),
        }
    }

    /// The transport traced.
    pub(crate) fn inner(&self) -> &T {
        &self.transport
    }
}

impl<T, W: Write> Trace<T, W> {
    /// Writes `event` to the sink, if any.  A failed write does not
    /// fail the read: the trace is a diagnostic.
    fn write(&mut self, event: &str) {
        if let Some(sink) = &mut self.sink {
            let _ = writeln!(sink, "{}", line(self.start.elapsed(), event));
        }
    }
}

impl<T: Transport, W: Write> Transport for Trace<T, W> {
    fn send(&mut self, report: &Report) -> io::Result<()> {
        self.write(&format!("send {}", hex(report)));
        self.transport.send(report)
    }

    fn wait_ready(&mut self) {
        self.transport.wait_ready();
    }

    fn receive(&mut self, timeout: Duration) -> io::Result<Option<Report>> {
        let report = self.transport.receive(timeout)?;
        let event = match &report {
            Some(report) => format!("recv {}", hex(report)),
            None => format!("recv none ({timeout:?} timeout)"),
        };
        self.write(&event);
        Ok(report)
    }
}

/// `trace <seconds> <event>`, the seconds to the millisecond.
fn line(elapsed: Duration, event: &str) -> String {
    format!("trace {:.3} {event}", elapsed.as_secs_f64())
}

/// The report's bytes as lowercase hex, space-separated.
fn hex(report: &Report) -> String {
    report
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect::<Vec<_>>()
        .join(" ")
}

#[cfg(test)]
mod tests {
    use std::collections::VecDeque;

    use super::*;

    /// A transport that answers every receive from `replies`.
    #[derive(Debug, Default)]
    struct Replies {
        replies: VecDeque<Report>,
        sent: Vec<Report>,
    }

    impl Transport for Replies {
        fn send(&mut self, report: &Report) -> io::Result<()> {
            self.sent.push(*report);
            Ok(())
        }

        fn receive(&mut self, _timeout: Duration) -> io::Result<Option<Report>> {
            Ok(self.replies.pop_front())
        }
    }

    const QUERY: Report = [0x01, 0x80, 0x33, 0x01, 0, 0, 0, 0];
    const REPLY: Report = [0x80, 0x80, 0x0a, 0xc4, 0x4e, 0x20, 0, 0];

    /// The trace's lines, without their elapsed seconds.
    fn events(sink: &[u8]) -> Vec<String> {
        String::from_utf8(sink.to_vec())
            .unwrap()
            .lines()
            .map(|line| line.splitn(3, ' ').nth(2).unwrap().to_owned())
            .collect()
    }

    #[test]
    fn traces_and_passes_through() {
        let replies = Replies {
            replies: VecDeque::from([REPLY]),
            ..Replies::default()
        };
        let mut trace = Trace::new(replies, Some(Vec::new()));
        trace.send(&QUERY).unwrap();
        assert_eq!(trace.receive(Duration::ZERO).unwrap(), Some(REPLY));
        assert_eq!(trace.receive(Duration::from_millis(500)).unwrap(), None);
        assert_eq!(trace.inner().sent, [QUERY]);
        assert_eq!(
            events(trace.sink.as_deref().unwrap()),
            [
                "send 01 80 33 01 00 00 00 00",
                "recv 80 80 0a c4 4e 20 00 00",
                "recv none (500ms timeout)",
            ]
        );
    }

    #[test]
    fn without_sink_traces_nothing() {
        let mut trace = Trace::new(Replies::default(), None::<Vec<u8>>);
        trace.send(&QUERY).unwrap();
        assert_eq!(trace.inner().sent, [QUERY]);
    }

    #[test]
    fn line_format() {
        assert_eq!(
            line(Duration::from_millis(1234), "send 01"),
            "trace 1.234 send 01"
        );
    }
}
