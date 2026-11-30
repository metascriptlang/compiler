// Aggregate for the js/ tier — one entry per file, so a lane can run the tier
// with a single `msc test`.

import "./sizeof";
import "./basic";
import "./result";
import "./int64Literal";
import "./awaitOperand";
import "./actorAwaitScope";
import "./concurrencyBoundary";
import "./testSuspension";
import "./accessCheck";
import "./sizedArrayAlloc";
import "./float32";
import "./intConv";
import "./intArith";
import "./intArithRun";
import "./uint32BitsRun";
import "./asConversion";
import "./downConversion";
import "./genericClassInstance";
import "./classLiteral";
import "./genericInstanceSpelling";
import "./aliasNarrowingCast";
import "./structFieldDecorators";
import "./collectionIdentity";
import "./byteViews";
import "./externPattern";
import "./armFromObject";
import "./propertyNames";
import "./logicalAssignment";
import "./cursorLocal";
import "./refParamOwner";
import "./globalReferences";
import "./bareReturnLineBreak";
import "./throwLineBreak";
import "./stringNative";
import "./aliasedExternImport";
import "./externImportDemand";
import "./processWithoutNode";
import "./valueParamCopy";

import "./declarations";
import "./declarationSource/emptySource";
import "./heldMemberPlaces";
