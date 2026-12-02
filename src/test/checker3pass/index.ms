// 3-pass Checker Isolation Test Suite
//
// Tests Pass 1 (collect) → Pass 2 (resolve) → Pass 3 (check) INVARIANTS
// directly on the post-check AST, without depending on transform / mono /
// codegen. Each scenario asserts:
//   1. No checker errors for valid programs
//   2. No GenericParam leakage in nodeType outside template decls
//   3. Specific node.nodeType structure matches expectation
//
// Scenarios are organized by the "source of binding" they exercise:
//   - explicit type args (`f<int32>(...)`)
//   - inferred from concrete leading args (`f(4, 1, arrow)`)
//   - inferred from backward expectedType (`let r: X = f<T>(...)`)
//   - generic methods, constructors, nested calls
//   - legitimate limitations (closure-first without hint)

import "./helpers";
import "./invariant";
import "./scenarios/explicitTypeArgs";
import "./scenarios/inferredFromArgs";
import "./scenarios/inferredFromReturn";
import "./scenarios/genericMethod";
import "./scenarios/genericConstructor";
import "./scenarios/newInfersFromConstructor";
import "./scenarios/nestedGeneric";
import "./scenarios/recursive";
import "./scenarios/overloadXGeneric";
import "./scenarios/overloadRanking";
import "./scenarios/limitations";
import "./scenarios/resultCarrierConversions";
import "./scenarios/textConversions";
import "./scenarios/literalTypeArgument";
import "./scenarios/constructorFieldAssignment";
import "./scenarios/promiseFlow";
import "./scenarios/nestedPromise";
import "./scenarios/awaitedThenable";
import "./scenarios/arcLiteralSafety";
import "./scenarios/atomicPayloadHooks";
import "./scenarios/hookHandCall";
import "./scenarios/returnBeforeBody";
import "./scenarios/generatorYields";
import "./scenarios/localForwardReferences";
import "./scenarios/ownInitializerReads";
import "./scenarios/moduleForwardReferences";
import "./scenarios/genericOperands";
import "./scenarios/unionMemberOrder";
import "./scenarios/unionConversion";
import "./scenarios/interfaceDownConversion";
import "./scenarios/selfRecursiveReturn";
import "./scenarios/constructionFieldInit";
import "./stress/deepNesting";
import "./stress/manyParams";
import "./stress/mixed";
import "./scenarios/charAcceptsOnlyChar";
import "./scenarios/charEqualsText";
import "./scenarios/tryOperandIsResult";
import "./scenarios/charArithmetic";
import "./scenarios/voidInUnion";
import "./scenarios/bareReturnInValueFunction";
import "./scenarios/textOfVoid";
import "./scenarios/methodOverrideSignature";
import "./scenarios/exhaustiveNarrowing";
import "./scenarios/classRoutineMembers";
import "./scenarios/classLineage";
import "./scenarios/functionReturnRepr";
import "./scenarios/narrowedWriteTarget";
import "./scenarios/nullableLiteralUnionTarget";
import "./scenarios/castReadsValueOfLast";
import "./scenarios/castBetweenDisjointTypes";
import "./scenarios/structViewIsNotAReference";
import "./scenarios/literalEqualityNarrowsNullable";
import "./scenarios/matchStructEquality";
import "./scenarios/objectOnlyAfterExtends";
import "./scenarios/instanceExtensionOffTypeName";
import "./scenarios/objectViewMissingField";
import "./scenarios/matchAlternativesNarrow";
import "./scenarios/capturedBindingNarrowing";
import "./scenarios/distinctClassFromValue";
import "./scenarios/spreadLiteralUnionMember";
import "./scenarios/classImplements";
import "./scenarios/distinctCollectionKey";
import "./scenarios/spreadLiteralFieldRefusals";
import "./scenarios/unionLiteralDiscriminant";
import "./scenarios/restTupleArity";
import "./scenarios/constraintMembers";
import "./scenarios/mappedTypeRefusals";
import "./scenarios/readonlyArrayForms";
import "./scenarios/literalLocalKeepsType";
import "./scenarios/overrideModifier";
import "./scenarios/constructorOverloads";
import "./scenarios/abstractMembers";
import "./scenarios/superMemberAccess";
import "./scenarios/anonymousFunctionAnnotations";
import "./scenarios/thisBeforeSuper";
import "./scenarios/utilityFunctionTypes";
import "./scenarios/genericRestInference";
import "./scenarios/inKeywordNarrows";
import "./scenarios/defaultCheckedAtDeclaration";
