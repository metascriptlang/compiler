#ifndef MS_TEST_BIGINT_ORACLE_H
#define MS_TEST_BIGINT_ORACLE_H

#include <stdint.h>

int32_t msBigintOracleAdd(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity);
int32_t msBigintOracleSub(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity);
int32_t msBigintOracleMul(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity);
int32_t msBigintOracleQuo(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity);
int32_t msBigintOracleRem(int32_t aNeg, const uint64_t* a, int64_t aCount, int32_t bNeg, const uint64_t* b, int64_t bCount, uint64_t* out, int64_t capacity);
int32_t msBigintOracleCompareAbs(const uint64_t* a, int64_t aCount, const uint64_t* b, int64_t bCount);
int32_t msBigintOracleShiftRightFloor(int32_t aNeg, const uint64_t* a, int64_t aCount, int64_t bits, uint64_t* out, int64_t capacity);
int32_t msBigintOracleShiftLeft(int32_t aNeg, const uint64_t* a, int64_t aCount, int64_t bits, uint64_t* out, int64_t capacity);
int32_t msBigintOracleModPow2(int32_t aNeg, const uint64_t* a, int64_t aCount, int64_t bits, uint64_t* out, int64_t capacity);

#endif
