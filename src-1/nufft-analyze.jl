close(io_img)
close(io_opd)

##
using Mmap
# io_img = open("/mnt/datadrive/DATA/2023-09-28/mmap-img-3.bin", "r");
# io_opd = open("/mnt/datadrive/DATA/2023-09-28/mmap-opd-3.bin", "r");

io_img = open("/mnt/datadrive/DATA/2023-10-03/mmap-img-7.bin", "r");
io_opd = open("/mnt/datadrive/DATA/2023-10-03/mmap-opd-7.bin", "r");

A_img_vec = mmap(io_img, Vector{Float32}, 384*340*25000);
A_img_all = reshape(A_img_vec, 384,340,25000);
A_opd_all = mmap(io_opd, Vector{Int64}, 25000)
izero = findfirst(==(0), A_opd_all)-1
A_opd_angstrom = Float32.(A_opd_all[1000:izero])
A_img = @views A_img_all[:,:,1000:izero]

## Compensate for the camera bias badness

using AstroImages
save("/mnt/datadrive/DATA/2023-10-03/mmap-img-7.fits", A_img)
imview(A_img[:,:,100])

##
using Plots

##
using Statistics

ts = sum(A_img[185:200,166:178,:],dims=(1,2))[:]
# ts = sum(A_img[360:end,10:40,:],dims=(1,2))[:]
ts .-= mean(ts)


# I_centreburst = argmax(ts)
# ts = ts[I_centreburst-1000:I_centreburst+1000]

plot(A_opd_angstrom, ts)
##
using FINUFFT

# desired number of Fourier modes (uniform outputs)
N = 250000

# Truncate to a symmetrical scan using a window function
using DSP
max_opd_trunc = min(abs(minimum(A_opd_angstrom)),maximum(A_opd_angstrom))
mask = findfirst(-max_opd_trunc .< A_opd_angstrom):findlast(A_opd_angstrom .< max_opd_trunc)
win = Windows.cosine(length(mask))

tsw = ts[mask] .* win

plot(A_opd_angstrom[mask], tsw)

##

P = finufft_makeplan(
    # Type-1 non-uniform FFT
    # Go from an unven grid of points to an even grid of "frequencies" (actually wavenumbers)
    1, # type
    # Number of output frequencies
    N,
    # if >=0, uses + sign in exponential, otherwise - sign.
    1,
    # Number of transforms
    1,
    # Tolerence
    1e-6,
    dtype=Float32,
    # kwargs...
)

# Set number of input points from scan

# FINUFFT requires us to use a periodicity of our input points lying in the domain
# (-3pi,3pi). We rescale our coordinates such that our circular domain
# extends to the longest scan we plan to make (25,000,000 angstrom = 2.5cm)

angstrom_to_arb_scalefact = 1 ./ (25_000_000 .* 1f0pi)
FINUFFT.finufft_setpts!(P, A_opd_angstrom[mask] .* angstrom_to_arb_scalefact)


win = Float32.(Windows.cosine(length(mask)))
wincube = (
    A_img[100:200,150:250,mask] .- 
    mean(A_img[100:200,150:250,mask],dims=3)
) .* reshape(win,1,1,:)


# ff = complex.(wincube[91,26,:])
ff = complex.(sum(wincube,dims=(1,2))[:])
out = zeros(ComplexF32, N)
@time finufft_exec!(P, ff, out)

# determining "frequencies" (actually wavenumbers)
# fftfreq returns [0:n÷2-1; -n÷2:-1]  * fs/n   where n is the number of frequencies
# and 
# fftfreqsout = [0:N÷2-1; -N÷2:-1] ./ (angstrom_to_arb_scalefact)/N
# The above matches fftw but does not appear to match FINUFFT.
# Use instead:
fftfreqsout_perAngstrom = [-N÷2:-1; 0:N÷2-1;] .* (angstrom_to_arb_scalefact) ./ N
fftfreqsout_per_m = fftfreqsout_perAngstrom .* 1f10
plot(fftfreqsout_per_m[fftfreqsout_per_m.>0], abs.(out[fftfreqsout_per_m.>0]), scale=:log10)

##
# now calculate actual light frequencies
waveout_m = 1 ./ fftfreqsout_per_m

dlamba_dnu = abs.([0; diff(fftfreqsout_per_m)./diff(waveout_m)])

# plot(fftfreqsout_per_m, abs.(out), yscale=:log10)
plot(waveout_m, abs.(out) .* dlamba_dnu, yscale=:log10)
# xlims!(0,NaN)
# xlims!(0,2e3)
# ylims!(50, 200000)

##




















##
# using FFTW
# ft = fft(ts)
# plot(abs.(ft), yscale=:log10)

# ##
# using Plots
# # izero = findfirst(==(0), A_opd)
# izero = findfirst(==(0), A_opd)-1
# # izero = size(A_opd,1)
# plot(A_opd[I_centreburst-1000:I_centreburst+1000])
# ##
# plot(A_opd[I_centreburst-1000:I_centreburst+1000]./1e10.*1e6, sum(A_img[:,:,I_centreburst-1000:I_centreburst+1000],dims=(1,2))[:])
# # xlims!(0, 500)


# ##
# plot(diff(A_opd[I_centreburst-1000:I_centreburst+1000-1]))
# ##
# using Statistics
# std(diff(A_opd[I_centreburst-1000:I_centreburst+1000-1]))

# ##
# using FFTW
# using CUDA
# A_img_cu = CUDA.zeros(eltype(A_img), size(A_img)[1:2]..., izero)
# @views copyto!(A_img_cu, A_img[:,:,I_centreburst-1000:I_centreburst+1000])
# CUDA.CUFFT.fft(A_img_cu,3)
# ##
# cube = fft(A_img[20:end-20,20:end-20,I_centreburst-500:I_centreburst+500],3)
# ##
# save("/mnt/datadrive/DATA/2023-09-28/ifts-cube-3.fits", abs.(cube[:,:,begin:end÷2]))



# ##
# save("/mnt/datadrive/DATA/2023-09-28/ifts-interferogram-3.fits", A_img[50:end-50,50:end-50,I_centreburst-1000:I_centreburst+1000])





# ##

# # calculate the transform
# c = ComplexF32.(tsw)

# # We need to come up with a pre-defined scaning between OPD and radians.
# # This scaling shoul dbe the same/similar to what is computed by fftfreq

# @time out = FINUFFT.nufft1d1(
#     A_opd_angstrom[mask] ./ (22f-3 / 1f-10) .* 2f0pi,
#     c,
#     +1,
#     1e-6,
#     N
# )
# @show size(out)
# plot(abs.(out),yscale=:log10)

# ## Now do the cube version
# win = Windows.cosine(length(mask))

# Too slow
# ftcube = mapslices(view(A_img, :,:,mask), dims=3) do px_interferogram

#     tsw = ts[mask] .* win

#     c = ComplexF32.(tsw)

#     ft = FINUFFT.nufft1d1(
#         A_opd_angstrom[mask] ./ (22f-3 / 1f-10) .* 1f0pi,
#         c,
#         +1,
#         1e-6,
#         N
#     )


# end

