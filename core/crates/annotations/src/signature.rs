//! Simplify signature centerlines in PDF page units before generating InkList and AP.

use crate::Point;

pub(crate) fn simplify(stroke: &mut Vec<Point>) {
    if stroke.len() <= 2 {
        return;
    }
    const TOLERANCE_SQUARED: f64 = 0.25 * 0.25;
    let last = stroke.len() - 1;
    let mut keep = vec![false; stroke.len()];
    keep[0] = true;
    keep[last] = true;
    let mut pending = vec![(0, last)];

    while let Some((start, end)) = pending.pop() {
        let mut largest_error = TOLERANCE_SQUARED;
        let mut split = start;
        for (index, &point) in stroke.iter().enumerate().take(end).skip(start + 1) {
            let error = distance_squared(point, stroke[start], stroke[end]);
            if error > largest_error {
                largest_error = error;
                split = index;
            }
        }
        if split == start {
            continue;
        }
        // Keep the recursion balanced for adversarial zigzags. Both halves are
        // rechecked against the same tolerance, even with a midpoint split.
        let quarter = (end - start) / 4;
        if split - start < quarter || end - split < quarter {
            split = start + (end - start) / 2;
        }
        keep[split] = true;
        pending.push((start, split));
        pending.push((split, end));
    }

    let mut flags = keep.into_iter();
    stroke.retain(|_| flags.next() == Some(true));
}

fn distance_squared(point: Point, a: Point, b: Point) -> f64 {
    let dx = f64::from(b.x) - f64::from(a.x);
    let dy = f64::from(b.y) - f64::from(a.y);
    let px = f64::from(point.x) - f64::from(a.x);
    let py = f64::from(point.y) - f64::from(a.y);
    let length_squared = dx * dx + dy * dy;
    let t = if length_squared == 0.0 {
        0.0
    } else {
        ((px * dx + py * dy) / length_squared).clamp(0.0, 1.0)
    };
    (px - t * dx).powi(2) + (py - t * dy).powi(2)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dense_signature_keeps_endpoints_and_stays_within_quarter_point() {
        let mut total = 0;
        for row in 0..10 {
            let original: Vec<_> = (0..5000)
                .map(|i| {
                    let x = i as f32 * 0.03;
                    Point::new(x, row as f32 * 5.0 + (x * 0.08).sin() * 5.0)
                })
                .collect();
            let mut simplified = original.clone();
            simplify(&mut simplified);
            assert_eq!(simplified.first(), original.first());
            assert_eq!(simplified.last(), original.last());
            for point in original {
                assert!(simplified
                    .windows(2)
                    .any(|line| { distance_squared(point, line[0], line[1]) <= 0.25 * 0.25 }));
            }
            total += simplified.len();
        }
        assert!(total < 500, "retained {total} points");
    }

    #[test]
    fn coincident_endpoints_preserve_a_large_excursion() {
        let origin = Point::new(0.0, 0.0);
        let peak = Point::new(2.0, 3.0);
        let mut points = vec![origin, Point::new(1.0, 1.5), peak, origin];
        simplify(&mut points);
        assert_eq!(points, vec![origin, peak, origin]);
    }
}
