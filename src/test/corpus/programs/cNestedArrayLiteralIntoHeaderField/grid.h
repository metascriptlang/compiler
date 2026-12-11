typedef int (*CorpusGridUnary)(int);

typedef struct CorpusGridRow { int xs[2]; } CorpusGridRow;
typedef struct CorpusGridFns { CorpusGridUnary fs[2]; } CorpusGridFns;
