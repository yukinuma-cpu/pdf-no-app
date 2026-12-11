#[derive(Clone, Copy)]
pub struct Area {
    pub left: u32,
    pub top: u32,
    right: u32,
    bottom: u32,
}

impl Area {
    pub fn width(self) -> u32 {
        self.right - self.left
    }

    pub fn height(self) -> u32 {
        self.bottom - self.top
    }

    pub fn scale(self, width: usize, height: usize, target_w: u32, target_h: u32) -> Self {
        let x = |value: u32| u64::from(value) * u64::from(target_w);
        let y = |value: u32| u64::from(value) * u64::from(target_h);
        Self {
            left: (x(self.left) / width as u64) as u32,
            right: x(self.right).div_ceil(width as u64) as u32,
            top: (y(self.top) / height as u64) as u32,
            bottom: y(self.bottom).div_ceil(height as u64) as u32,
        }
    }
}

pub fn detect_areas(map: &[f32], width: usize, height: usize) -> Vec<Area> {
    let mut remaining: Vec<_> = map.iter().map(|&score| score > 0.3).collect();
    let mut boxes = Vec::new();
    let mut component = Vec::new();
    for seed in 0..map.len() {
        if !std::mem::take(&mut remaining[seed]) {
            continue;
        }
        component.push(seed);
        let (mut left, mut top) = (seed % width, seed / width);
        let (mut right, mut bottom) = (left + 1, top + 1);
        let mut score = 0.;
        let mut size = 0;
        while let Some(pixel) = component.pop() {
            let (x, y) = (pixel % width, pixel / width);
            left = left.min(x);
            top = top.min(y);
            right = right.max(x + 1);
            bottom = bottom.max(y + 1);
            score += map[pixel];
            size += 1;
            for ny in y.saturating_sub(1)..=(y + 1).min(height - 1) {
                for nx in x.saturating_sub(1)..=(x + 1).min(width - 1) {
                    let next = ny * width + nx;
                    if std::mem::take(&mut remaining[next]) {
                        component.push(next);
                    }
                }
            }
        }
        let (w, h) = (right - left, bottom - top);
        if w.min(h) < 3 || score / (size as f32) < 0.6 {
            continue;
        }
        // Approximate DB's polygon expansion with area/perimeter for the bounding box.
        let pad = (3 * w * h).div_ceil(4 * (w + h));
        boxes.push(Area {
            left: left.saturating_sub(pad) as u32,
            top: top.saturating_sub(pad) as u32,
            right: (right + pad).min(width) as u32,
            bottom: (bottom + pad).min(height) as u32,
        });
    }
    boxes
}

pub struct Line {
    pub area: Area,
    pub text: String,
}

pub fn arrange(mut lines: Vec<Line>, vertical: bool, category: &str) -> String {
    let grid = matches!(category, "table" | "form");
    // Horizontal multicolumn pages can be split at a clear vertical gutter.
    if !vertical && category == "multicolumn" {
        lines.sort_by_key(|line| line.area.left);
        let mut right = 0;
        let mut split = 0;
        let mut gap = 0;
        for (index, line) in lines.iter().enumerate() {
            let distance = line.area.left.saturating_sub(right);
            if index > 0 && distance > gap.max(line.area.height()) {
                split = index;
                gap = distance;
            }
            right = right.max(line.area.right);
        }
        if split > 0 {
            let right_column = lines.split_off(split);
            return [arrange(lines, false, ""), arrange(right_column, false, "")].join("\n");
        }
    }

    let primary = |area: Area| {
        if vertical {
            (u32::MAX - area.right, u32::MAX - area.left)
        } else {
            (area.top, area.bottom)
        }
    };
    lines.sort_by_key(|line| {
        let (start, end) = primary(line.area);
        (start + (end - start) / 2, line.area.left, line.area.top)
    });
    let mut groups: Vec<Vec<Line>> = Vec::new();
    for line in lines {
        let (start, end) = primary(line.area);
        if let Some(group) = groups.last_mut() {
            let (first, last) = primary(group[0].area);
            let overlap = end.min(last).saturating_sub(start.max(first));
            if overlap * 2 >= (end - start).min(last - first) {
                group.push(line);
                continue;
            }
        }
        groups.push(vec![line]);
    }
    groups
        .into_iter()
        .map(|mut group| {
            group.sort_by_key(|line| {
                if vertical {
                    line.area.top
                } else {
                    line.area.left
                }
            });
            let texts: Vec<_> = group.into_iter().map(|line| line.text).collect();
            texts.join(if vertical {
                ""
            } else if grid {
                "\t"
            } else {
                " "
            })
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(left: u32, top: u32, text: &str) -> Line {
        Line {
            area: Area {
                left,
                top,
                right: left + 8,
                bottom: top + 8,
            },
            text: text.into(),
        }
    }

    #[test]
    fn vertical_columns_read_right_to_left_then_down() {
        assert_eq!(
            arrange(
                vec![line(10, 2, "左"), line(30, 12, "下"), line(31, 2, "上")],
                true,
                ""
            ),
            "上下\n左"
        );
    }

    #[test]
    fn grid_groups_cells_by_row() {
        assert_eq!(
            arrange(
                vec![line(20, 0, "B"), line(1, 2, "A"), line(1, 13, "C")],
                false,
                "table"
            ),
            "A\tB\nC"
        );
    }

    #[test]
    fn detection_ignores_low_probability_noise_and_clips_padding() {
        let mut map = vec![0.4; 36];
        map.fill(0.);
        for row in map.chunks_exact_mut(6).take(3) {
            row[..3].fill(0.9);
        }
        map[35] = 0.95;
        let boxes = detect_areas(&map, 6, 6);
        assert_eq!(boxes.len(), 1);
        assert_eq!(
            (boxes[0].left, boxes[0].top, boxes[0].right, boxes[0].bottom),
            (0, 0, 5, 5)
        );
    }
}
