export const src: int32[] = [];
export const dst: int32[] = [];
for (let i = 0; i < 2048; i++) {
	src.push(i == 10 ? 1500000000 : 1);
	dst.push(-1);
}
