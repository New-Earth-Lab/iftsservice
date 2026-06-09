close(io_img)
close(io_opd)

##
using Mmap
io_img = open("/mnt/datadrive/DATA/IFTS/mmap-img-5.bin", "r");
io_opd = open("/mnt/datadrive/DATA/IFTS/mmap-opd-5.bin", "r");

A_img_vec = mmap(io_img, Vector{Float32}, 384*340*25000);
A_img = reshape(A_img_vec, 384,340,25000);
A_opd = mmap(io_opd, Vector{Int64}, 25000)

## Compensate for the camera bias badness
##
using AstroImages

imview(A_img[:,:,100])

##
using Plots


##


ts = sum(A_img[185:200,166:178,1:izero],dims=(1,2))[:]
ts .-= mean(ts)


I_centreburst = argmax(ts)
ts = ts[I_centreburst-1000:I_centreburst+1000]

# plot(A_opd[1000:izero]./1e10.*1e6, ts)
plot(ts)
##
ft = fft(ts)
plot(abs.(ft), yscale=:log10)

##
using Plots
# izero = findfirst(==(0), A_opd)
izero = findfirst(==(0), A_opd)-1
# izero = size(A_opd,1)
plot(A_opd[I_centreburst-1000:I_centreburst+1000])
##
plot(A_opd[I_centreburst-1000:I_centreburst+1000]./1e10.*1e6, sum(A_img[:,:,I_centreburst-1000:I_centreburst+1000],dims=(1,2))[:])
# xlims!(0, 500)


##
plot(diff(A_opd[I_centreburst-1000:I_centreburst+1000-1]))
##
using Statistics
std(diff(A_opd[I_centreburst-1000:I_centreburst+1000-1]))

##
using FFTW
using CUDA
A_img_cu = CUDA.zeros(eltype(A_img), size(A_img)[1:2]..., izero)
@views copyto!(A_img_cu, A_img[:,:,I_centreburst-1000:I_centreburst+1000])
CUDA.CUFFT.fft(A_img_cu,3)
##
cube = fft(A_img[20:end-20,20:end-20,I_centreburst-500:I_centreburst+500],3)
##
save("/mnt/datadrive/DATA/2023-09-28/ifts-cube-3.fits", abs.(cube[:,:,begin:end÷2]))



##
save("/mnt/datadrive/DATA/2023-09-28/ifts-interferogram-3.fits", A_img[50:end-50,50:end-50,I_centreburst-1000:I_centreburst+1000])