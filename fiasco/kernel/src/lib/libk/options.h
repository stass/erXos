// Modified by erXos: Ready_place, where a context enters its ready-queue level.
#pragma once

#include <cxx/type_traits>

class Reschedule
{
public:
#if !defined(__GNUC__) || __GNUC__ >= 13 || (__GNUC__ == 12 && __GNUC_MINOR__ > 2)
  enum class Enum { No, Yes };
  using enum Enum;
#else
  enum Enum { No, Yes };
#endif

  constexpr Reschedule(Enum v) : _value(v) {}

  friend constexpr bool operator==(Reschedule const &lhs, Reschedule const &rhs)
  { return lhs._value == rhs._value; }

  constexpr Reschedule &operator|=(Reschedule const &rhs) &
  {
    if (_value == No)
      _value = rhs._value;
    return *this;
  }

  static constexpr Reschedule when(bool b)
  { return Reschedule { b ? Yes : No }; }
  template<typename T> requires (cxx::is_integral_v<T>)
  static constexpr Reschedule if_not_zero(T val) { return when(val != T{0}); }
  template<typename T> requires (cxx::is_integral_v<T>)
  static constexpr Reschedule if_zero(T val) { return when(val == T{0}); }

private:
  Enum _value;
};


// Modified by erXos: where a context entering its level of the ready queue
// goes (docs/design-fiasco.md, "Bands"). Put_back is the front, for a context
// resuming a turn it holds: one put back as it is preempted or switched away
// from, one that holds the current timeslice, and one whose wake preempts the
// running context. Newly_ready is the back, behind its equals, for every other
// context: one woken while it cannot preempt, one whose parameters or level
// changed, one whose quantum ran out. So a level runs its ready contexts in the
// order they became ready (POSIX XSH 2.8.4; FreeBSD's runq_add).
enum class Ready_place { Put_back, Newly_ready };
