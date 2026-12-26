# Hi, I'm Felix

I like getting a lot out of hardware that others have given up on, and I write down what worked and what did not.

## What I work on

- **[Mistral 5 Nano on two MI50](https://github.com/mi50-lab/mistral-5-nano-mi50):** a 95-billion-parameter model at 209 tokens per second on two graphics cards from 2018, limited to 150 W each. Built together with [Oktay](https://github.com/Oki92).
- **[Flash Next on two MI50](https://github.com/mi50-lab/flash-next-mi50):** a 177-billion-parameter model on the same two cards, 114 to 122 tokens per second.
- **[Object detection on old NVIDIA cards](https://github.com/mi50-lab/pascal-tensorrt-yolo):** a faster engine for the GTX 10 series.
- **Home Assistant,** and using less power everywhere.

## My machines

- **AI server:** Intel i7-7700 on an ASUS Prime Z270-A, 64 GB RAM, 2× AMD MI50 32 GB (64 GB together), GTX 1060 6 GB, 1 TB NVMe, Proxmox.
- **Always-on server:** ARCTIC Senza without a single fan, Ryzen 7 5700G, 32 GB RAM, 1 TB NVMe, Ubuntu. About 20 W.
- **Mini PC:** Beelink Mini S, Intel N150, 32 GB RAM, 1 TB NVMe, Proxmox. Runs Home Assistant on about 16 W.
- **Gaming PC:** HP OMEN, Core i9-12900K, RTX 3080 Ti 12 GB, 32 GB RAM, 2× 1 TB NVMe, Windows. Sleeps until it is needed.

## How I work

AI assistants write most of the code and check each other's work. I ask the questions, set the limits, test and decide. A change stays only if the measurements say so.
