#include "testing/testing.hpp"

#include "drape_frontend/reserve_boundary.hpp"

#include "geometry/clipping.hpp"

namespace reserve_boundary_tests
{
size_t Segments(std::vector<std::vector<m2::PointD>> const & paths)
{
  size_t count = 0;
  for (auto const & p : paths)
    count += p.size() - 1;
  return count;
}

UNIT_TEST(ReserveBoundary_ExcludesTriangleDiagonal)
{
  df::ReserveBoundary b;
  b.AddTriangle({0, 0}, {2, 0}, {2, 2});
  b.AddTriangle({0, 0}, {0, 2}, {2, 2});
  auto const paths = b.Build();
  TEST_EQUAL(paths.size(), 1, ());
  TEST_EQUAL(Segments(paths), 4, ());
  TEST_EQUAL(paths.front().front(), paths.front().back(), ());
  for (size_t i = 1; i < paths.front().size(); ++i)
    TEST(paths.front()[i].x == paths.front()[i - 1].x || paths.front()[i].y == paths.front()[i - 1].y, ());
}

UNIT_TEST(ReserveBoundary_HoleAndDisconnectedComponent)
{
  df::ReserveBoundary b;
  m2::PointD const outer[] = {{0, 0}, {4, 0}, {4, 4}, {0, 4}};
  m2::PointD const inner[] = {{1, 1}, {3, 1}, {3, 3}, {1, 3}};
  for (size_t i = 0; i < 4; ++i)
  {
    auto const j = (i + 1) % 4;
    b.AddTriangle(outer[i], outer[j], inner[j]);
    b.AddTriangle(outer[i], inner[j], inner[i]);
  }
  b.AddTriangle({10, 10}, {11, 10}, {10, 11});
  auto const paths = b.Build();
  TEST_EQUAL(paths.size(), 3, ());
  TEST_EQUAL(Segments(paths), 11, ());
  for (auto const & path : paths)
    TEST_EQUAL(path.front(), path.back(), ());
}

UNIT_TEST(ReserveBoundary_TileClippingDoesNotCloseAtTileEdge)
{
  df::ReserveBoundary b;
  b.AddTriangle({0, 0}, {4, 0}, {4, 4});
  b.AddTriangle({0, 0}, {4, 4}, {0, 4});
  std::vector<m2::SharedSpline> inside;
  for (auto const & path : b.Build())
    m2::ClipPathByRect({1, 1, 3, 3}, path, inside);
  TEST(inside.empty(), ("No invented outline around an interior tile"));
  std::vector<m2::SharedSpline> crossing;
  for (auto const & path : b.Build())
    m2::ClipPathByRect({1, -1, 3, 1}, path, crossing);
  TEST_EQUAL(crossing.size(), 1, ());
  for (auto const & p : crossing.front()->GetPath())
    TEST_EQUAL(p.y, 0.0, ("Only the original boundary is retained"));
}

UNIT_TEST(ReserveBoundary_DegenerateTriangleHasNoBoundary)
{
  df::ReserveBoundary b;
  b.AddTriangle({0, 0}, {1, 1}, {2, 2});
  b.AddTriangle({0, 0}, {0, 0}, {1, 0});
  TEST(b.Build().empty(), ());
}
}  // namespace reserve_boundary_tests
