// The ZeroTier core counts packets for Prometheus. The browser does not need that (and the original needs threads).
#pragma once
#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>
namespace prometheus {
	typedef std::map<const std::string, const std::string> Labels;
	struct Metric {
		Metric() {}
		Metric(const char *, const char *) {}
		template<class T> Metric &operator+=(T) { return *this; }
		template<class T> Metric &operator-=(T) { return *this; }
		template<class T> Metric &operator=(T) { return *this; }
		void operator++() {}
		void operator++(int) {}
		void operator--() {}
		void operator--(int) {}
		template<class T> void Observe(T) {}
	};
	struct Family {
		Family() {}
		Family(const char *, const char *) {}
		Metric Add(const Labels &) { return Metric(); }
	};
	template<class T> struct Histogram : Metric {
		Histogram() {}
		Histogram(const Metric &) {}
	};
	template<class T> struct CustomFamily {
		T &Add(const Labels &, const std::vector<uint64_t> & = {}) { static T metric; return metric; }
	};
	template<class T> struct Builder {
		Builder &Name(const char *) { return *this; }
		Builder &Help(const char *) { return *this; }
		template<class R> CustomFamily<T> &Register(R &) { static CustomFamily<T> family; return family; }
	};
	namespace simpleapi {
		struct Registry {};
		struct SaveToFile {};
		typedef Family counter_family_t, gauge_family_t;
		typedef Metric counter_metric_t, gauge_metric_t;
	}
}
