#!/bin/sh
cmd=`realpath $0`
_DIR=`dirname $cmd`
cd $_DIR

udevadm control --stop-exec-queue

__insmod()
{
	if [ -f "$1" ];then
		insmod $@
	fi
}

__insmod rga3.ko

__insmod rknpu.ko
__insmod snd-soc-rv1106.ko

udevadm control --start-exec-queue
