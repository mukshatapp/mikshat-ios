#pragma once

#include "geometry/point2d.hpp"

#include <map>
#include <set>
#include <utility>
#include <vector>

namespace df
{
// Collect before tile clipping: shared triangle edges are not reserve boundaries.
class ReserveBoundary
{
  using Point = std::pair<double, double>;
  using Edge = std::pair<Point, Point>;

  static Edge Key(Point a, Point b) { return a < b ? Edge(a, b) : Edge(b, a); }
  std::map<Edge, unsigned> m_edges;

public:
  void AddTriangle(m2::PointD const & a, m2::PointD const & b, m2::PointD const & c)
  {
    if (m2::CrossProduct(b - a, c - a) == 0.0)
      return;
    Point const p[] = {{a.x, a.y}, {b.x, b.y}, {c.x, c.y}};
    for (int i = 0; i < 3; ++i)
      ++m_edges[Key(p[i], p[(i + 1) % 3])];
  }

  std::vector<std::vector<m2::PointD>> Build() const
  {
    std::map<Point, std::vector<Point>> neighbours;
    std::set<Edge> unused;
    for (auto const & [edge, count] : m_edges)
    {
      if (count != 1)
        continue;
      unused.insert(edge);
      neighbours[edge.first].push_back(edge.second);
      neighbours[edge.second].push_back(edge.first);
    }

    std::vector<std::vector<m2::PointD>> paths;
    while (!unused.empty())
    {
      auto const edge = *unused.begin();
      unused.erase(unused.begin());
      Point const start = edge.first;
      Point current = edge.second;
      std::vector<m2::PointD> path = {{start.first, start.second}, {current.first, current.second}};
      while (current != start)
      {
        bool found = false;
        for (auto const & next : neighbours.at(current))
        {
          if (unused.erase(Key(current, next)) == 0)
            continue;
          current = next;
          path.emplace_back(current.first, current.second);
          found = true;
          break;
        }
        if (!found)
          break;
      }
      paths.push_back(std::move(path));
    }
    return paths;
  }
};
}  // namespace df
