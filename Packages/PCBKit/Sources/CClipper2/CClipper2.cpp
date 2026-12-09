// C API over Clipper2's int64 API. See include/CClipper2.h for ownership rules.

#include "CClipper2.h"

#include <memory>
#include <new>
#include <vector>

#include "clipper2/clipper.h"

using namespace Clipper2Lib;

struct CClipperResult {
    std::vector<int64_t> xy;
    std::vector<size_t> counts;
    std::vector<ptrdiff_t> parents;
    std::vector<uint8_t> holes;

    void append(const Path64 &path, ptrdiff_t parent, bool hole) {
        xy.reserve(xy.size() + 2 * path.size());
        for (const Point64 &point : path) {
            xy.push_back(point.x);
            xy.push_back(point.y);
        }
        counts.push_back(path.size());
        parents.push_back(parent);
        holes.push_back(hole ? 1 : 0);
    }

    void appendPaths(const Paths64 &paths) {
        for (const Path64 &path : paths) {
            append(path, -1, false);
        }
    }

    // Pre-order, so a parent always comes before its children.
    void appendTree(const PolyPath64 &node, ptrdiff_t parent) {
        for (size_t i = 0; i < node.Count(); ++i) {
            const PolyPath64 *child = node.Child(i);
            ptrdiff_t index = static_cast<ptrdiff_t>(counts.size());
            append(child->Polygon(), parent, child->IsHole());
            appendTree(*child, index);
        }
    }
};

namespace {

Paths64 makePaths(const int64_t *xy, const size_t *counts, size_t count) {
    Paths64 paths;
    if (count == 0 || xy == nullptr || counts == nullptr) {
        return paths;
    }
    paths.reserve(count);
    size_t offset = 0;
    for (size_t i = 0; i < count; ++i) {
        Path64 path;
        path.reserve(counts[i]);
        for (size_t j = 0; j < counts[i]; ++j) {
            path.emplace_back(xy[offset], xy[offset + 1]);
            offset += 2;
        }
        paths.push_back(std::move(path));
    }
    return paths;
}

ClipType clipType(CClipperClipType type) {
    switch (type) {
    case CClipperClipTypeIntersection: return ClipType::Intersection;
    case CClipperClipTypeUnion: return ClipType::Union;
    case CClipperClipTypeDifference: return ClipType::Difference;
    case CClipperClipTypeXor: return ClipType::Xor;
    }
    return ClipType::NoClip;
}

FillRule fillRule(CClipperFillRule rule) {
    switch (rule) {
    case CClipperFillRuleEvenOdd: return FillRule::EvenOdd;
    case CClipperFillRuleNonZero: return FillRule::NonZero;
    case CClipperFillRulePositive: return FillRule::Positive;
    case CClipperFillRuleNegative: return FillRule::Negative;
    }
    return FillRule::NonZero;
}

JoinType joinType(CClipperJoinType type) {
    switch (type) {
    case CClipperJoinTypeSquare: return JoinType::Square;
    case CClipperJoinTypeBevel: return JoinType::Bevel;
    case CClipperJoinTypeRound: return JoinType::Round;
    case CClipperJoinTypeMiter: return JoinType::Miter;
    }
    return JoinType::Round;
}

EndType endType(CClipperEndType type) {
    switch (type) {
    case CClipperEndTypePolygon: return EndType::Polygon;
    case CClipperEndTypeJoined: return EndType::Joined;
    case CClipperEndTypeButt: return EndType::Butt;
    case CClipperEndTypeSquare: return EndType::Square;
    case CClipperEndTypeRound: return EndType::Round;
    }
    return EndType::Polygon;
}

} // namespace

extern "C" {

// Exceptions must not cross into C or Swift, so every entry point catches all
// of them and reports failure as NULL.

CClipperResult *cclipper_boolean(
    CClipperClipType clip_type, CClipperFillRule fill_rule,
    const int64_t *subject_xy, const size_t *subject_counts, size_t subject_count,
    const int64_t *clip_xy, const size_t *clip_counts, size_t clip_count,
    bool tree) {
    try {
        Clipper64 clipper;
        clipper.AddSubject(makePaths(subject_xy, subject_counts, subject_count));
        clipper.AddClip(makePaths(clip_xy, clip_counts, clip_count));
        auto result = std::make_unique<CClipperResult>();
        if (tree) {
            PolyTree64 polytree;
            if (!clipper.Execute(clipType(clip_type), fillRule(fill_rule), polytree)) {
                return nullptr;
            }
            result->appendTree(polytree, -1);
        } else {
            Paths64 solution;
            if (!clipper.Execute(clipType(clip_type), fillRule(fill_rule), solution)) {
                return nullptr;
            }
            result->appendPaths(solution);
        }
        return result.release();
    } catch (...) {
        return nullptr;
    }
}

CClipperResult *cclipper_offset(
    const int64_t *xy, const size_t *counts, size_t count,
    double delta, CClipperJoinType join_type, CClipperEndType end_type,
    double miter_limit, double arc_tolerance, bool tree) {
    try {
        ClipperOffset offset(miter_limit, arc_tolerance);
        offset.AddPaths(makePaths(xy, counts, count), joinType(join_type), endType(end_type));
        auto result = std::make_unique<CClipperResult>();
        if (tree) {
            PolyTree64 polytree;
            offset.Execute(delta, polytree);
            if (offset.ErrorCode() != 0) {
                return nullptr;
            }
            result->appendTree(polytree, -1);
        } else {
            Paths64 solution;
            offset.Execute(delta, solution);
            if (offset.ErrorCode() != 0) {
                return nullptr;
            }
            result->appendPaths(solution);
        }
        return result.release();
    } catch (...) {
        return nullptr;
    }
}

void cclipper_result_free(CClipperResult *result) {
    delete result;
}

size_t cclipper_result_path_count(const CClipperResult *result) {
    return result->counts.size();
}

size_t cclipper_result_point_count(const CClipperResult *result) {
    return result->xy.size() / 2;
}

const int64_t *cclipper_result_xy(const CClipperResult *result) {
    return result->xy.empty() ? nullptr : result->xy.data();
}

const size_t *cclipper_result_counts(const CClipperResult *result) {
    return result->counts.empty() ? nullptr : result->counts.data();
}

ptrdiff_t cclipper_result_parent(const CClipperResult *result, size_t path_index) {
    return path_index < result->parents.size() ? result->parents[path_index] : -1;
}

bool cclipper_result_is_hole(const CClipperResult *result, size_t path_index) {
    return path_index < result->holes.size() && result->holes[path_index] != 0;
}

const char *cclipper_version(void) {
    return CLIPPER2_VERSION;
}

} // extern "C"
