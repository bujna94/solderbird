/*
 * CClipper2: a small C API over the vendored Clipper2 polygon library.
 *
 * This header is plain C so Swift can import it without C++ interop. The
 * implementation (CClipper2.cpp) is C++ and calls Clipper2's int64 API.
 *
 * Paths are passed as flat arrays:
 *   xy      interleaved coordinates x0, y0, x1, y1, ... (2 * total points)
 *   counts  the number of points in each path, in order
 *   count   the number of paths
 * `xy` and `counts` may be NULL when `count` is 0. Input arrays are only read
 * during the call; the caller keeps ownership of them.
 *
 * Every operation returns a newly allocated CClipperResult that the caller
 * owns and must release with cclipper_result_free(), or NULL when the
 * operation failed (out of memory or an internal Clipper2 error). Pointers
 * returned by the cclipper_result_* accessors borrow from the result and are
 * valid until it is freed.
 *
 * Every call builds its own Clipper2 objects and shares no state, so calls are
 * safe to make concurrently from any thread.
 */

#ifndef CCLIPPER2_H
#define CCLIPPER2_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

typedef enum __attribute__((enum_extensibility(closed))) CClipperClipType {
    CClipperClipTypeIntersection = 1,
    CClipperClipTypeUnion = 2,
    CClipperClipTypeDifference = 3,
    CClipperClipTypeXor = 4,
} CClipperClipType;

typedef enum __attribute__((enum_extensibility(closed))) CClipperFillRule {
    CClipperFillRuleEvenOdd = 0,
    CClipperFillRuleNonZero = 1,
    CClipperFillRulePositive = 2,
    CClipperFillRuleNegative = 3,
} CClipperFillRule;

typedef enum __attribute__((enum_extensibility(closed))) CClipperJoinType {
    CClipperJoinTypeSquare = 0,
    CClipperJoinTypeBevel = 1,
    CClipperJoinTypeRound = 2,
    CClipperJoinTypeMiter = 3,
} CClipperJoinType;

/* Polygon offsets closed paths. The others treat paths as open polylines:
 * Joined closes them and offsets both sides; Butt, Square and Round choose
 * the end caps. */
typedef enum __attribute__((enum_extensibility(closed))) CClipperEndType {
    CClipperEndTypePolygon = 0,
    CClipperEndTypeJoined = 1,
    CClipperEndTypeButt = 2,
    CClipperEndTypeSquare = 3,
    CClipperEndTypeRound = 4,
} CClipperEndType;

/* Opaque result: a list of closed paths, each with an optional parent. */
typedef struct CClipperResult CClipperResult;

/*
 * Boolean operation between subject and clip paths (both closed).
 * With `tree` set, results are listed in pre-order with parent links, so outer
 * contours, holes and islands within holes can be recovered; otherwise every
 * path is top level and nesting is unknown.
 */
CClipperResult *_Nullable cclipper_boolean(
    CClipperClipType clip_type, CClipperFillRule fill_rule,
    const int64_t *_Nullable subject_xy, const size_t *_Nullable subject_counts, size_t subject_count,
    const int64_t *_Nullable clip_xy, const size_t *_Nullable clip_counts, size_t clip_count,
    bool tree);

/*
 * Offsets (inflates when `delta` > 0, shrinks when < 0) paths by `delta`
 * coordinate units, like Clipper2's InflatePaths. `miter_limit` is a multiple
 * of `delta` (Clipper2's default is 2). `arc_tolerance` is the largest allowed
 * deviation of round joins and caps from a true arc, in coordinate units; 0
 * picks Clipper2's default. With `tree` set, results carry nesting as in
 * cclipper_boolean.
 */
CClipperResult *_Nullable cclipper_offset(
    const int64_t *_Nullable xy, const size_t *_Nullable counts, size_t count,
    double delta, CClipperJoinType join_type, CClipperEndType end_type,
    double miter_limit, double arc_tolerance, bool tree);

/* Releases a result. Passing NULL does nothing. */
void cclipper_result_free(CClipperResult *_Nullable result);

/* Number of paths in the result. */
size_t cclipper_result_path_count(const CClipperResult *result);

/* Total number of points over all paths. */
size_t cclipper_result_point_count(const CClipperResult *result);

/* Interleaved coordinates of all paths, 2 * point_count values; NULL when empty. */
const int64_t *_Nullable cclipper_result_xy(const CClipperResult *result);

/* Points in each path, path_count values; NULL when empty. */
const size_t *_Nullable cclipper_result_counts(const CClipperResult *result);

/* Index of the path's parent, or -1 for a top-level path. */
ptrdiff_t cclipper_result_parent(const CClipperResult *result, size_t path_index);

/* Whether the path is a hole in its parent (only ever true for tree results). */
bool cclipper_result_is_hole(const CClipperResult *result, size_t path_index);

/* The vendored Clipper2 version, e.g. "2.0.1". */
const char *cclipper_version(void);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif /* CCLIPPER2_H */
