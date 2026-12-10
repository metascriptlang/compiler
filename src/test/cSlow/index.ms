// Aggregate for the cSlow/ tier: the c/ tier files whose tests all run 2 s or more, one entry per
// file, slowest first so the shards of `--tests-shard` split the time evenly.

import "./instanceWarm";
import "./loweredUnits";
import "./loweredRoundTrip";
import "./lowerOrder";
import "./storeSeal";
import "./hookHome";
import "./blockSumEmit";
import "./macroCacheStates";
import "./typedArraySpanEmit";
import "./blockStoreEmit";
import "./restoredObjectCompileDir";
import "./killedCheckWarm";
import "./zipLockstepEmit";
import "./debugRestoreEqualsCold";
import "./exactIntegerNumberEmit";
import "./localObjectRetention";
import "./analysisOrder";
import "./iterArrowEmit";
import "./lambdaLeafEmit";
import "./blockSizeEmit";
import "./atomicCellGate";
import "./alternatingTreesVerdict";
import "./readonlyArrayHook";
import "./concatSourcesEmit";
import "./arrayResultFillEmit";
import "./typedArrayFillIntegerDomain";
import "./atomicCellEmit";
import "./preludeComptimeTables";
import "./bufferSearchChecks";
import "./base64TailChecks";
import "./stepSeal";
import "./stdCryptoNotEmitted";
import "./bufferFieldChecks";
import "./walkerFrames";
import "./headerSizeTSlots";
