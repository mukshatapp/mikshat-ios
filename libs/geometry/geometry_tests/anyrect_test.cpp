#include "testing/testing.hpp"

#include "geometry/any_rect2d.hpp"

#include <array>
#include <cmath>
#include <utility>

namespace m2
{
UNIT_TEST(AnyRect_TestConvertTo)
{
  AnyRectD const r(PointD(0, 0), ang::Angle<double>(math::pi / 4), RectD(0, 0, 10, 10));

  PointD const pt1(100, 0);

  double const sqrt2 = sqrt(2.0);
  TEST(r.ConvertTo(pt1).EqualDxDy(PointD(100 / sqrt2, -100 / sqrt2), 10e-5), ());
  TEST(r.ConvertTo(PointD(100, 100)).EqualDxDy(PointD(100 * sqrt2, 0), 10e-5), ());

  AnyRectD r1(PointD(100, 100), ang::Angle<double>(math::pi / 4), RectD(0, 0, 10, 10));

  PointD pt(100, 100 + 50 * sqrt2);

  TEST(r1.ConvertTo(pt).EqualDxDy(PointD(50, 50), 10e-5), ());
}

UNIT_TEST(AnyRect_TestConvertFrom)
{
  AnyRectD const r(PointD(100, 100), ang::Angle<double>(math::pi / 6), RectD(0, 0, 10, 10));

  double const sqrt3 = sqrt(3.0);
  TEST(r.ConvertFrom(PointD(50, 0)).EqualDxDy(PointD(100 + 50 * sqrt3 / 2, 100 + 50 * 1 / 2.0), 10e-5), ());
  TEST(r.ConvertTo(PointD(100 + 50 * sqrt3 / 2, 100 + 50 * 1.0 / 2)).EqualDxDy(PointD(50, 0), 10e-5), ());
}

UNIT_TEST(AnyRect_ZeroRect)
{
  AnyRectD const r0(RectD(0, 0, 0, 0));
  PointD const centerPt(300.0, 300.0);
  AnyRectD const r1(Offset(r0, centerPt));
  TEST_EQUAL(r1.GlobalCenter(), centerPt, ());
  AnyRectD const r2(Inflate(r0, 2.0, 2.0));
  TEST_EQUAL(r2.GetLocalRect(), RectD(-2, -2, 2, 2), ());
}

UNIT_TEST(AnyRect_TestIntersection)
{
  AnyRectD const r0(PointD(93.196, 104.21), ang::Angle<double>(+1.03), RectD(2, 0, 4, 15));
  AnyRectD const r1(PointD(99.713, 116.02), ang::Angle<double>(-1.03), RectD(0, 0, 14, 14));

  std::array<PointD, 4> pts;
  r0.GetGlobalPoints(pts);
  r1.ConvertTo(pts);
  RectD r2(pts[0].x, pts[0].y, pts[0].x, pts[0].y);
  r2.Add(pts[1]);
  r2.Add(pts[2]);
  r2.Add(pts[3]);

  TEST(r1.GetLocalRect().IsIntersect(r2) == false, ());
}

UNIT_TEST(AnyRect_TestIsIntersect)
{
  auto const pi6 = ang::Angle<double>(math::pi / 6);
  auto const pi8 = ang::Angle<double>(math::pi / 8);

  AnyRectD const r0(PointD(100, 100), pi6, RectD(0, 0, 50, 20));
  AnyRectD const r1(PointD(100, 100), pi6, RectD(0, -10, 50, 10));
  AnyRectD const r2(PointD(100, 100), pi6, RectD(0, -21, 50, -1));

  TEST(r0.IsIntersect(r1), ());
  TEST(r1.IsIntersect(r2), ());
  TEST(!r0.IsIntersect(r2), ());
  TEST(r1.IsIntersect(r2), ());

  AnyRectD const r3(PointD(50, 50), pi8, RectD(0, 0, 80, 30));
  TEST(r0.IsIntersect(r3), ());
}

UNIT_TEST(AnyRect_IsIntersect_PreservesEdges)
{
  AnyRectD const a(RectD(0, 0, 1, 10));
  AnyRectD const b(PointD(-5, 7), ang::AngleD(-math::pi / 6), RectD(0, 0, 15, 20));

  TEST(a.IsIntersect(b), ());
  TEST(b.IsIntersect(a), ());
}

UNIT_TEST(AnyRect_IsIntersect_TranslatedCopies)
{
  PointD const origin(45.0, 25.83325349280172);
  double constexpr h = 0.3155893042114560898;
  for (double const angle : {0.0, 0.37, math::pi / 6})
  {
    AnyRectD const rect(origin, ang::AngleD(angle), RectD(-h, -h, h, h));
    AnyRectD const copy = rect;
    TEST(rect.IsIntersect(rect), (angle));
    TEST(rect.IsIntersect(copy), (angle));
    TEST(copy.IsIntersect(rect), (angle));
    TEST(rect.IsRectInside(rect), (angle));
    TEST(rect.IsRectInside(copy), (angle));
    TEST(copy.IsRectInside(rect), (angle));
  }
}

UNIT_TEST(AnyRect_IsIntersect_ParallelEdges)
{
  PointD const origin(45.0, 25.83325349280172);
  double constexpr h = 0.3155893042114560898;
  // A finite direction also supports the -ffast-math test configurations.
  double const gap = std::nextafter(h, 1.0);
  double const overlap = std::nextafter(h, 0.0);
  TEST_GREATER(gap, h, ());
  TEST_LESS(overlap, h, ());
  for (double const angle : {0.0, 0.37})
  {
    AnyRectD const rect(origin, ang::AngleD(angle), RectD(-h, -h, h, h));
    for (auto const [left, intersects] : {std::pair{overlap, true}, {h, true}, {gap, false}, {2 * h, false}})
    {
      AnyRectD const other(origin, ang::AngleD(angle), RectD(left, -h, 3 * h, h));
      TEST_EQUAL(rect.IsIntersect(other), intersects, (angle, left));
      TEST_EQUAL(other.IsIntersect(rect), intersects, (angle, left));
    }
  }
}

UNIT_TEST(AnyRect_IsIntersect_ParallelOrigins)
{
  PointD const origin(45.0, 25.83325349280172);
  RectD const bounds(-0.3, -0.3, 0.3, 0.3);
  for (double const angle : {0.0, 0.37})
  {
    AnyRectD const rect(origin, ang::AngleD(angle), bounds);
    AnyRectD const overlapping(origin + PointD(0.2, 0.1), ang::AngleD(angle), bounds);
    AnyRectD const disjoint(origin + PointD(2.0, 0.1), ang::AngleD(angle), bounds);
    TEST(rect.IsIntersect(overlapping), (angle));
    TEST(overlapping.IsIntersect(rect), (angle));
    TEST(!rect.IsIntersect(disjoint), (angle));
    TEST(!disjoint.IsIntersect(rect), (angle));
  }
}

UNIT_TEST(AnyRect_IsIntersect_DifferentAngles)
{
  PointD const origin(45.0, 25.83325349280172);
  RectD const bounds(-0.3, -0.3, 0.3, 0.3);
  AnyRectD const rect(origin, ang::AngleD(0.37), bounds);
  AnyRectD const overlapping(origin + PointD(0.2, 0.1), ang::AngleD(-0.53), bounds);
  AnyRectD const disjoint(origin + PointD(2.0, 0.1), ang::AngleD(-0.53), bounds);
  TEST(rect.IsIntersect(overlapping), ());
  TEST(overlapping.IsIntersect(rect), ());
  TEST(!rect.IsIntersect(disjoint), ());
  TEST(!disjoint.IsIntersect(rect), ());
}

UNIT_TEST(AnyRect_SetSizesToIncludePoint)
{
  AnyRectD rect(PointD(100, 100), ang::Angle<double>(math::pi / 6), RectD(0, 0, 50, 50));

  TEST(!rect.IsPointInside(PointD(0, 0)), ());
  TEST(!rect.IsPointInside(PointD(200, 200)), ());

  rect.SetSizesToIncludePoint(PointD(0, 0));
  TEST(rect.IsPointInside(PointD(0, 0)), ());

  rect.SetSizesToIncludePoint(PointD(200, 200));
  TEST(rect.IsPointInside(PointD(200, 200)), ());
}
}  // namespace m2
